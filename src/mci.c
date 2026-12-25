/*
 * MCI CD audio for the recompiled host.
 *
 * DAYTONA.EXE plays its music through the MCI CD player, not through
 * DirectSound: sub_00456F30 opens the "cdaudio" device, sub_00456DD0 walks the
 * track table with MCI_STATUS (number of tracks, then each track's start
 * position), sub_00457320 starts a track with MCI_PLAY, and three other
 * functions stop and close it. DirectSound carries the sound effects only.
 *
 * A Linux port has no CD-ROM drive, and the game's directory holds no audio
 * files at all, so this implements the MCI device against a "virtual CD": a
 * directory of WAV tracks that stand in for the disc. Point DAYTONA_CD_DIR at
 * it (default "<game>/cdda"); every *.wav in it, in name order, is one track.
 * Playback is pushed into win32hle's host audio stream, so it is mixed with
 * the DirectSound effects and comes out of the same device.
 *
 * Without that directory the device reports itself as not installed, which is
 * what a machine with no CD drive does: the game keeps running with effects
 * and skips the music.
 */
#define _DEFAULT_SOURCE
#include <dirent.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/stat.h>
#include <unistd.h>

#include "mci.h"

#include "win32hle.h"

/* ---- MCI message and error codes (mmsystem.h) ------------------------------
 * The command numbers are not contiguous: MCI_STATUS is 0x814, while 0x80C is
 * MCI_SPIN, and MCI_INFO / MCI_GETDEVCAPS sit at 0x80A / 0x80B. Getting one of
 * these wrong makes the game's whole CD path silently give up. */
#define MCI_OPEN                0x0803
#define MCI_CLOSE               0x0804
#define MCI_PLAY                0x0806
#define MCI_SEEK                0x0807
#define MCI_STOP                0x0808
#define MCI_PAUSE               0x0809
#define MCI_INFO                0x080A
#define MCI_GETDEVCAPS          0x080B
#define MCI_SET                 0x080D
#define MCI_STATUS              0x0814
#define MCI_RESUME              0x0855

#define MCI_FROM                0x00010000u
#define MCI_TO                  0x00020000u
#define MCI_NOTIFY              0x00000001u

#define MCI_STATUS_LENGTH           1
#define MCI_STATUS_POSITION         2
#define MCI_STATUS_NUMBER_OF_TRACKS 3
#define MCI_STATUS_MODE             4
#define MCI_STATUS_MEDIA_PRESENT    5
#define MCI_STATUS_TIME_FORMAT      6
#define MCI_STATUS_READY            7
#define MCI_STATUS_CURRENT_TRACK    8

#define MCI_MODE_READY 0x20C
#define MCI_MODE_STOP  0x20D
#define MCI_MODE_PLAY  0x20E
#define MCI_MODE_PAUSE 0x20F

/* MM_MCINOTIFY: the message MCI posts to the MCI_NOTIFY callback window. */
#define MM_MCINOTIFY           0x03B9
#define MCI_NOTIFY_SUCCESSFUL  0x0001

#define MCI_FORMAT_MILLISECONDS 0
#define MCI_FORMAT_HMS          1
#define MCI_FORMAT_MSF          2

#define MMSYSERR_NOERROR               0
#define MCIERR_UNRECOGNIZED_COMMAND    261
#define MCIERR_INVALID_DEVICE_ID       263
#define MCIERR_DEVICE_NOT_INSTALLED    268
#define MCIERR_NULL_PARAMETER_BLOCK    270
#define MCIERR_UNSUPPORTED_FUNCTION    274

/* Parameter block layouts: only the first four DWORDs are ever read, and the
 * three MCI_*_PARMS structures agree on them. */
#define PB_CALLBACK 0
#define PB_RETURN   4
#define PB_ITEM     8
#define PB_TRACK    12

#define MAX_TRACKS 99
#define DEVICE_ID  1u

typedef struct {
    char path[1200];
    double seconds;
} track_t;

typedef struct {
    int open;
    int format;          /* MCI_FORMAT_* the guest asked for */
    int media_present;
    int n_tracks;
    track_t tracks[MAX_TRACKS];

    /* playback */
    pthread_t thread;
    int thread_live;
    volatile int stop_requested;
    volatile int paused;
    int stream;
    int current_track;   /* 0-based, -1 = none */
    double position;     /* seconds into the disc */
    int mode;
    uint32_t notify_hwnd; /* where MM_MCINOTIFY goes when a track ends */
} cd_t;

static cd_t s_cd;
static pthread_mutex_t s_lock = PTHREAD_MUTEX_INITIALIZER;

/* The music bus, as the settings menu sets it. Effects go through
 * hle_dsound_set_master; the CD stream is a mixer stream of its own, so it
 * needs its own gain, and it has to survive a track change (a new stream). */
static float s_gain = 1.0f;

/* ---- WAV reading ----------------------------------------------------------- */

static uint32_t rd32(const uint8_t *p) { return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24); }
static uint16_t rd16(const uint8_t *p) { return (uint16_t)(p[0] | (p[1] << 8)); }

typedef struct {
    FILE *f;
    int channels;
    int rate;
    int bits;
    long data_start;
    long data_bytes;
} wav_t;

static int wav_open(const char *path, wav_t *w)
{
    uint8_t hdr[12];
    FILE *f = fopen(path, "rb");
    if (!f)
        return -1;
    if (fread(hdr, 1, sizeof hdr, f) != sizeof hdr || memcmp(hdr, "RIFF", 4) || memcmp(hdr + 8, "WAVE", 4)) {
        fclose(f);
        return -1;
    }

    int have_fmt = 0;
    for (;;) {
        uint8_t ch[8];
        if (fread(ch, 1, 8, f) != 8)
            break;
        uint32_t size = rd32(ch + 4);
        if (!memcmp(ch, "fmt ", 4)) {
            uint8_t fmt[40];
            if (size < 16 || size > sizeof fmt || fread(fmt, 1, size, f) != size) {
                fclose(f);
                return -1;
            }
            int tag = rd16(fmt);
            if (tag != 1) { /* not PCM: this player does not decode it */
                fclose(f);
                return -1;
            }
            w->channels = rd16(fmt + 2);
            w->rate = (int)rd32(fmt + 4);
            w->bits = rd16(fmt + 14);
            have_fmt = 1;
        } else if (!memcmp(ch, "data", 4)) {
            w->data_start = ftell(f);
            w->data_bytes = (long)size;
            break;
        } else {
            if (fseek(f, (long)size + (long)(size & 1), SEEK_CUR) != 0)
                break;
        }
    }

    if (!have_fmt || w->data_start <= 0 || w->channels < 1 || w->channels > 2 ||
        (w->bits != 8 && w->bits != 16) || w->rate < 4000) {
        fclose(f);
        return -1;
    }
    /* A truncated or streamed header can claim more than the file holds. */
    long here = ftell(f);
    fseek(f, 0, SEEK_END);
    long end = ftell(f);
    fseek(f, w->data_start, SEEK_SET);
    if (w->data_bytes <= 0 || w->data_bytes > end - w->data_start)
        w->data_bytes = end - w->data_start;
    (void)here;

    w->f = f;
    return 0;
}

/* ---- track discovery ------------------------------------------------------- */

static int cmp_names(const void *a, const void *b)
{
    return strcasecmp(*(const char *const *)a, *(const char *const *)b);
}

static void load_tracks(void)
{
    s_cd.n_tracks = 0;

    const char *dir = getenv("DAYTONA_CD_DIR");
    char fallback[1024];
    if (!dir || !*dir) {
        const char *game = getenv("DAYTONA_GAME_DIR");
        if (!game || !*game)
            game = ".";
        snprintf(fallback, sizeof fallback, "%s/cdda", game);
        dir = fallback;
    }

    DIR *d = opendir(dir);
    if (!d) {
        fprintf(stderr, "[mci] no virtual CD at %s: CD music disabled\n", dir);
        return;
    }

    char *names[MAX_TRACKS * 2];
    int n = 0;
    struct dirent *e;
    while ((e = readdir(d)) && n < (int)(sizeof names / sizeof names[0])) {
        size_t len = strlen(e->d_name);
        if (len > 4 && !strcasecmp(e->d_name + len - 4, ".wav"))
            names[n++] = strdup(e->d_name);
    }
    closedir(d);
    if (!n) {
        fprintf(stderr, "[mci] %s holds no *.wav tracks: CD music disabled\n", dir);
        return;
    }
    qsort(names, (size_t)n, sizeof names[0], cmp_names);

    for (int i = 0; i < n && s_cd.n_tracks < MAX_TRACKS; ++i) {
        char path[1200];
        snprintf(path, sizeof path, "%s/%s", dir, names[i]);
        wav_t w;
        if (wav_open(path, &w) != 0) {
            fprintf(stderr, "[mci] track %s: not PCM WAV, skipped\n", names[i]);
            free(names[i]);
            continue;
        }
        track_t *t = &s_cd.tracks[s_cd.n_tracks++];
        snprintf(t->path, sizeof t->path, "%s", path);
        t->seconds = w.rate > 0
            ? (double)w.data_bytes / (double)(w.rate * w.channels * (w.bits / 8))
            : 0.0;
        fclose(w.f);
        free(names[i]);
    }

    /* The CD player numbers tracks from 1 and the game's table expects a
     * short lead-in before track 1 to seek into, so keep the raw index. */
    fprintf(stderr, "[mci] virtual CD: %d track(s) in %s", s_cd.n_tracks, dir);
    for (int i = 0; i < s_cd.n_tracks; ++i)
        fprintf(stderr, " [%d] %.1fs", i + 1, s_cd.tracks[i].seconds);
    fprintf(stderr, "\n");
}

static double disc_start(int track)
{
    double t = 0.0;
    for (int i = 0; i < track && i < s_cd.n_tracks; ++i)
        t += s_cd.tracks[i].seconds;
    return t;
}

static double disc_total(void)
{
    return disc_start(s_cd.n_tracks);
}

/* Convert seconds into whatever time format the guest selected. */
static uint32_t time_value(double seconds, int format)
{
    if (seconds < 0.0)
        seconds = 0.0;
    switch (format) {
    case MCI_FORMAT_MILLISECONDS:
        return (uint32_t)(seconds * 1000.0);
    case MCI_FORMAT_HMS: {
        uint32_t total = (uint32_t)seconds;
        return ((total / 3600) << 16) | (((total / 60) % 60) << 8) | (total % 60);
    }
    case MCI_FORMAT_MSF:
    default: {
        uint32_t m = (uint32_t)(seconds / 60.0);
        uint32_t s = (uint32_t)seconds % 60;
        uint32_t f = (uint32_t)((seconds - (double)(uint32_t)seconds) * 75.0);
        if (f > 74)
            f = 74;
        return (m << 16) | (s << 8) | f;
    }
    }
}

static double time_seconds(uint32_t v, int format)
{
    switch (format) {
    case MCI_FORMAT_MILLISECONDS:
        return (double)v / 1000.0;
    case MCI_FORMAT_HMS:
        return (double)((v >> 16) & 0xFF) * 3600.0 + (double)((v >> 8) & 0xFF) * 60.0 + (double)(v & 0xFF);
    case MCI_FORMAT_MSF:
    default:
        return (double)((v >> 16) & 0xFF) * 60.0 + (double)((v >> 8) & 0xFF) +
               (double)(v & 0xFF) / 75.0;
    }
}

/* ---- playback thread ------------------------------------------------------- */

typedef struct {
    int track;
    double offset;     /* seconds into the track */
    double limit;      /* stop here, <0 = end of track */
} play_req_t;

/* A real CD player does not stop at a track boundary unless it was told to.
 * MCI_PLAY with a start position and no end marker runs on through the rest of
 * the disc, which is what a tabletop player does when you press play on track
 * 3: tracks 4, 5 and 6 follow. Nothing in the game asks for a stop between
 * tracks, so the port has to chain them itself - otherwise the music ends after
 * one track (about three minutes into an eight-lap race) and never comes back,
 * because the game only reacts to MM_MCINOTIFY at the end of the disc. */
static void *player_thread(void *arg)
{
    play_req_t req = *(play_req_t *)arg;
    free(arg);

    int stream = -1, stream_rate = 0, stream_ch = 0;
    int track = req.track;
    double offset = req.offset;     /* into the first track */
    double limit = req.limit;       /* into the first track, <0 = end of disc */
    int finished_all = 0;           /* reached the end of the disc, not stopped */

    while (track >= 0 && track < s_cd.n_tracks && !s_cd.stop_requested) {
        wav_t w;
        if (wav_open(s_cd.tracks[track].path, &w) != 0) {
            fprintf(stderr, "[mci] play: cannot read %s\n", s_cd.tracks[track].path);
            break;
        }
        if (stream < 0 || w.rate != stream_rate || w.channels != stream_ch) {
            /* the mixer resamples per stream, so a format change means a new
             * stream; a CD has one format throughout, so this only fires on a
             * hand-made virtual CD */
            if (stream >= 0)
                hle_audio_stream_close(stream);
            stream = hle_audio_stream_open(w.rate, w.channels);
            if (stream < 0) {
                fprintf(stderr, "[mci] play: no audio device\n");
                fclose(w.f);
                break;
            }
            s_cd.stream = stream, stream_rate = w.rate, stream_ch = w.channels;
            hle_audio_stream_gain(stream, s_gain);
        }

        const int frame_bytes = w.channels * (w.bits / 8);
        long skip = (long)(offset * (double)w.rate) * frame_bytes;
        if (skip > 0)
            fseek(w.f, w.data_start + skip, SEEK_SET);
        long data_end = w.data_start + w.data_bytes;
        int limit_ends_here = 0;
        if (limit >= 0.0) {
            long limit_bytes = (long)(limit * (double)w.rate) * frame_bytes;
            if (w.data_start + limit_bytes < data_end) {
                data_end = w.data_start + limit_bytes;
                limit_ends_here = 1;
            }
        }

        pthread_mutex_lock(&s_lock);
        s_cd.current_track = track;
        pthread_mutex_unlock(&s_lock);

        enum { CHUNK = 2048 };
        int16_t buf[CHUNK * 2];
        while (!s_cd.stop_requested) {
            if (s_cd.paused) {
                usleep(20 * 1000);
                continue;
            }
            long left = data_end - ftell(w.f);
            if (left <= 0)
                break;
            /* Keep roughly half a second queued; the mixer owns the rest. */
            if (hle_audio_stream_queued(stream) > w.rate / 2) {
                usleep(10 * 1000);
                continue;
            }
            int want = CHUNK;
            if ((long)want * frame_bytes > left)
                want = (int)(left / frame_bytes);
            if (want <= 0)
                break;
            size_t got = fread(buf, (size_t)frame_bytes, (size_t)want, w.f);
            if (!got)
                break;
            if (w.bits == 8) {
                /* Expand unsigned bytes to int16 back to front: writing buf[i]
                 * touches bytes 2i and 2i+1, which are ahead of the byte i still
                 * to be read. */
                uint8_t *b8 = (uint8_t *)buf;
                size_t nsamp = got * (size_t)w.channels;
                for (size_t i = nsamp; i-- > 0;)
                    buf[i] = (int16_t)(((int)b8[i] - 128) << 8);
            }
            hle_audio_stream_push(stream, buf, (int)got);

            pthread_mutex_lock(&s_lock);
            s_cd.position = disc_start(track) + offset +
                            (double)(ftell(w.f) - w.data_start - skip) /
                                (double)(w.rate * frame_bytes);
            pthread_mutex_unlock(&s_lock);
        }
        fclose(w.f);
        if (s_cd.stop_requested || limit_ends_here)
            break;
        offset = 0.0, limit = -1.0;
        track++;
        if (track >= s_cd.n_tracks)
            finished_all = 1;
    }

    int was_stopped = s_cd.stop_requested;
    if (stream >= 0) {
        hle_audio_stream_close(stream);
        s_cd.stream = -1;
    }
    if (!was_stopped) {
        pthread_mutex_lock(&s_lock);
        s_cd.mode = MCI_MODE_STOP;
        if (finished_all || track >= s_cd.n_tracks)
            s_cd.position = disc_total();
        uint32_t hwnd = s_cd.notify_hwnd;
        pthread_mutex_unlock(&s_lock);
        /* A real CD player reports the end to the window the guest asked for
         * with MCI_NOTIFY. Without it the game plays one track and then waits
         * forever, because it advances its playlist from here. */
        if (hwnd) {
            if (getenv("DAYTONA_LOG_MCI"))
                fprintf(stderr, "[mci] end of disc -> MM_MCINOTIFY to %08X\n", hwnd);
            hle_post_message(hwnd, MM_MCINOTIFY, MCI_NOTIFY_SUCCESSFUL, DEVICE_ID);
        }
    }
    return NULL;
}

static void stop_playback(void)
{
    if (!s_cd.thread_live)
        return;
    s_cd.stop_requested = 1;
    pthread_join(s_cd.thread, NULL);
    s_cd.thread_live = 0;
    s_cd.stop_requested = 0;
    s_cd.paused = 0;
    s_cd.mode = MCI_MODE_STOP;
}

/* ---- the device ------------------------------------------------------------ */

static int track_at(double seconds)
{
    double start = 0.0;
    for (int i = 0; i < s_cd.n_tracks; ++i) {
        if (seconds < start + s_cd.tracks[i].seconds)
            return i;
        start += s_cd.tracks[i].seconds;
    }
    return s_cd.n_tracks ? s_cd.n_tracks - 1 : -1;
}

static uint32_t do_status(uint32_t parms, uint32_t flags)
{
    if (!parms)
        return MCIERR_NULL_PARAMETER_BLOCK;
    uint32_t item = MEM32(parms + PB_ITEM);
    uint32_t track = MEM32(parms + PB_TRACK);
    uint32_t result = 0;

    (void)flags; /* the game sets MCI_STATUS_ITEM plus a stray 0x10 */
    switch (item) {
    case MCI_STATUS_NUMBER_OF_TRACKS:
        result = (uint32_t)s_cd.n_tracks;
        break;
    case MCI_STATUS_LENGTH:
        result = time_value(track >= 1 && track <= (uint32_t)s_cd.n_tracks
                                ? s_cd.tracks[track - 1].seconds
                                : disc_total(),
                            s_cd.format);
        break;
    case MCI_STATUS_POSITION:
        result = time_value(track >= 1 && track <= (uint32_t)s_cd.n_tracks
                                ? disc_start((int)track - 1)
                                : s_cd.position,
                            s_cd.format);
        break;
    case MCI_STATUS_CURRENT_TRACK:
        result = (uint32_t)((s_cd.current_track >= 0 ? s_cd.current_track : 0) + 1);
        break;
    case MCI_STATUS_MODE:
        result = (uint32_t)s_cd.mode;
        break;
    case MCI_STATUS_MEDIA_PRESENT:
        result = (uint32_t)s_cd.media_present;
        break;
    case MCI_STATUS_TIME_FORMAT:
        result = (uint32_t)s_cd.format;
        break;
    case MCI_STATUS_READY:
        result = 1;
        break;
    default:
        return MCIERR_UNRECOGNIZED_COMMAND;
    }
    MEM32(parms + PB_RETURN) = result;
    return MMSYSERR_NOERROR;
}

static uint32_t do_play(uint32_t parms, uint32_t flags)
{
    if (!parms)
        return MCIERR_NULL_PARAMETER_BLOCK;
    if (!s_cd.n_tracks)
        return MCIERR_DEVICE_NOT_INSTALLED;

    stop_playback();
    s_cd.notify_hwnd = (flags & MCI_NOTIFY) ? MEM32(parms + PB_CALLBACK) : 0;

    /* MCI_PLAY_PARMS: dwCallback, dwFrom, dwTo. The game fills dwFrom/dwTo
     * with the track's MSF span but never sets MCI_FROM / MCI_TO in its flag
     * word (it passes 0xD), so the times are taken from the block whenever it
     * carries anything, and the flags only confirm the meaning. */
    uint32_t raw_from = MEM32(parms + PB_RETURN);
    uint32_t raw_to = MEM32(parms + PB_TRACK);

    double from = 0.0;
    double to = -1.0;
    if ((flags & MCI_FROM) || raw_from || raw_to)
        from = time_seconds(raw_from, s_cd.format);
    if ((flags & MCI_TO) || raw_to)
        to = time_seconds(raw_to, s_cd.format);
    if (to >= 0.0 && to <= from)
        to = -1.0;

    int track = track_at(from);
    if (track < 0)
        return MCIERR_DEVICE_NOT_INSTALLED;

    play_req_t *req = (play_req_t *)calloc(1, sizeof *req);
    req->track = track;
    req->offset = from - disc_start(track);
    req->limit = to >= 0.0 ? to - disc_start(track) : -1.0;

    s_cd.current_track = track;
    s_cd.position = from;
    s_cd.mode = MCI_MODE_PLAY;
    s_cd.stop_requested = 0;
    s_cd.paused = 0;
    if (pthread_create(&s_cd.thread, NULL, player_thread, req) != 0) {
        free(req);
        s_cd.mode = MCI_MODE_STOP;
        return MCIERR_DEVICE_NOT_INSTALLED;
    }
    s_cd.thread_live = 1;
    fprintf(stderr, "[mci] play track %d from %.2fs%s\n", track + 1, from,
            to >= 0.0 ? " (to marker)" : "");
    return MMSYSERR_NOERROR;
}

static uint32_t mci_dispatch(uint32_t dev, uint32_t msg, uint32_t flags, uint32_t parms)
{
    switch (msg) {
    case MCI_OPEN:
        if (s_cd.open)
            return MMSYSERR_NOERROR;
        if (!s_cd.n_tracks)
            return MCIERR_DEVICE_NOT_INSTALLED;   /* no disc: the game keeps working */
        s_cd.open = 1;
        s_cd.media_present = 1;
        s_cd.mode = MCI_MODE_STOP;
        s_cd.stream = -1;
        s_cd.current_track = -1;
        return MMSYSERR_NOERROR;

    case MCI_CLOSE:
        stop_playback();
        s_cd.open = 0;
        s_cd.media_present = 0;
        s_cd.mode = MCI_MODE_STOP;
        return MMSYSERR_NOERROR;

    case MCI_SET:
        if (!s_cd.open)
            return MCIERR_INVALID_DEVICE_ID;
        /* MCI_SET_PARMS: dwCallback, dwTimeFormat, dwAudio. The game asks for
         * MSF and passes 0xa as its flag word, so read the format directly
         * rather than trusting the flags. */
        if (parms) {
            uint32_t fmt = MEM32(parms + PB_RETURN);
            if (fmt <= MCI_FORMAT_MSF)
                s_cd.format = (int)fmt;
        }
        return MMSYSERR_NOERROR;

    case MCI_STATUS:
        if (!s_cd.open)
            return MCIERR_INVALID_DEVICE_ID;
        return do_status(parms, flags);

    case MCI_PLAY:
        if (!s_cd.open)
            return MCIERR_INVALID_DEVICE_ID;
        return do_play(parms, flags);

    case MCI_STOP:
        if (!s_cd.open)
            return MCIERR_INVALID_DEVICE_ID;
        stop_playback();
        s_cd.paused = 0;
        return MMSYSERR_NOERROR;

    case MCI_PAUSE:
        if (!s_cd.open)
            return MCIERR_INVALID_DEVICE_ID;
        if (s_cd.mode == MCI_MODE_PLAY) {
            s_cd.paused = 1;
            s_cd.mode = MCI_MODE_PAUSE;
        }
        return MMSYSERR_NOERROR;

    case MCI_RESUME:
        if (!s_cd.open)
            return MCIERR_INVALID_DEVICE_ID;
        if (s_cd.paused) {
            s_cd.paused = 0;
            s_cd.mode = MCI_MODE_PLAY;
        }
        return MMSYSERR_NOERROR;

    case MCI_SEEK:
        if (!s_cd.open)
            return MCIERR_INVALID_DEVICE_ID;
        if (parms && (flags & MCI_TO))
            s_cd.position = time_seconds(MEM32(parms + PB_TRACK), s_cd.format);
        return MMSYSERR_NOERROR;

    case MCI_GETDEVCAPS:
        if (parms) {
            /* MCI_GETDEVCAPS_CAN_PLAY | CAN_SEEK(forward) | CAN_EJECT off */
            MEM32(parms + PB_RETURN) = (flags & 0x4) ? 0x100u : 0u;
        }
        return MMSYSERR_NOERROR;

    case MCI_INFO:
        if (parms)
            MEM32(parms + PB_RETURN) = 0;
        return MMSYSERR_NOERROR;

    default:
        (void)dev;
        return MCIERR_UNRECOGNIZED_COMMAND;
    }
}

void daytona_mci_startup(void)
{
    load_tracks();
}

void daytona_mci_set_gain(float gain)
{
    if (!(gain >= 0.0f))
        gain = 0.0f;                 /* also catches NaN from a bad config */
    if (gain > 1.0f)
        gain = 1.0f;
    s_gain = gain;
    pthread_mutex_lock(&s_lock);
    if (s_cd.stream >= 0)
        hle_audio_stream_gain(s_cd.stream, gain);
    pthread_mutex_unlock(&s_lock);
}

uint32_t daytona_mci_send_command_a(uint32_t dev, uint32_t msg, uint32_t flags, uint32_t parms)
{
    uint32_t rc = mci_dispatch(dev, msg, flags, parms);

    if (getenv("DAYTONA_LOG_MCI")) {
        static const struct { uint32_t msg; const char *name; } names[] = {
            { MCI_OPEN, "OPEN" }, { MCI_CLOSE, "CLOSE" }, { MCI_PLAY, "PLAY" },
            { MCI_STOP, "STOP" }, { MCI_PAUSE, "PAUSE" }, { MCI_RESUME, "RESUME" },
            { MCI_SEEK, "SEEK" }, { MCI_STATUS, "STATUS" }, { MCI_SET, "SET" },
            { MCI_GETDEVCAPS, "GETDEVCAPS" }, { MCI_INFO, "INFO" },
        };
        const char *name = "?";
        for (size_t i = 0; i < sizeof names / sizeof names[0]; ++i)
            if (names[i].msg == msg)
                name = names[i].name;
        fprintf(stderr, "[mci] %-10s flags=0x%04X parms=%08X", name, flags, parms);
        if (parms)
            fprintf(stderr, " cb=%08X from=%u to=%u",
                    MEM32(parms + PB_CALLBACK), MEM32(parms + PB_RETURN), MEM32(parms + PB_TRACK));
        fprintf(stderr, " -> %u\n", rc);
    }
    return rc;
}
