/*
 * game_zip.c - small, dependency-light ZIP extractor for mobile game import.
 *
 * iOS passes the picked archive's local path straight to daytona_extract_zip()
 * from daytona_ios_ui.m. Android's GameImporter.java streams directly from the
 * SAF content:// Uri with java.util.zip.ZipInputStream (same CRC / path / size
 * guards), so the zip never needs to be materialized on flash first.
 *
 * Uses zlib (-lz, in both the Android NDK and the iOS SDK) and reads the
 * central directory so CRC32 and uncompressed sizes can be verified even for
 * archives written with data descriptors. No copyrighted code.
 */
#define _POSIX_C_SOURCE 200809L

#include <errno.h>
#include <fcntl.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <unistd.h>
#include <zlib.h>

#include "game_zip.h"

#define CHUNK 65536u
#define MAX_UNCOMP_ENTRY (1024u * 1024u * 1024u)
#define MAX_DEPTH 16

static uint16_t rd16(const unsigned char *p)
{
    return (uint16_t)(p[0] | ((uint16_t)p[1] << 8));
}

static uint32_t rd32(const unsigned char *p)
{
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8) |
           ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}

static int set_err(char *err, size_t errsz, const char *fmt, ...)
{
    if (err && errsz) {
        va_list ap;
        va_start(ap, fmt);
        vsnprintf(err, errsz, fmt, ap);
        va_end(ap);
        err[errsz - 1] = '\0';
    }
    return -1;
}

static int pread_full(int fd, void *buf, size_t n, off_t off)
{
    unsigned char *p = (unsigned char *)buf;
    size_t done = 0;
    while (done < n) {
        ssize_t r = pread(fd, p + done, n - done, off + (off_t)done);
        if (r <= 0)
            return -1;
        done += (size_t)r;
    }
    return 0;
}

static int write_full(int fd, const void *buf, size_t n)
{
    const unsigned char *p = (const unsigned char *)buf;
    size_t done = 0;
    while (done < n) {
        ssize_t w = write(fd, p + done, n - done);
        if (w <= 0) {
            if (w < 0 && errno == EINTR)
                continue;
            return -1;
        }
        done += (size_t)w;
    }
    return 0;
}

static int mkdir_p(const char *path)
{
    char tmp[2048];
    size_t n = strlen(path);
    if (!n || n >= sizeof tmp)
        return -1;
    memcpy(tmp, path, n + 1);
    for (size_t i = 1; i < n; ++i) {
        if (tmp[i] == '/') {
            tmp[i] = 0;
            if (mkdir(tmp, 0755) != 0 && errno != EEXIST)
                return -1;
            tmp[i] = '/';
        }
    }
    if (mkdir(tmp, 0755) != 0 && errno != EEXIST)
        return -1;
    return 0;
}

/* Normalise one entry name into a safe relative path under dst_dir.
 * Returns 1 to keep, 0 to skip (directory / junk / unsafe). */
static int entry_rel_path(const unsigned char *raw, size_t rawlen, int is_dir,
                          char *rel, size_t relsz)
{
    char in[1024];
    size_t out = 0;
    int first = 1;

    if (!rawlen || rawlen >= sizeof in)
        return 0;
    memcpy(in, raw, rawlen);
    in[rawlen] = 0;
    for (size_t i = 0; i < rawlen; ++i) {
        if (in[i] == '\\')
            in[i] = '/';
        if (in[i] == 0)
            return 0; /* embedded NUL: refuse */
    }

    const char *p = in;
    while (*p) {
        while (*p == '/')
            ++p;
        if (!*p)
            break;
        const char *seg = p;
        while (*p && *p != '/')
            ++p;
        size_t slen = (size_t)(p - seg);

        if (slen == 1 && seg[0] == '.')
            continue;
        if (slen == 2 && seg[0] == '.' && seg[1] == '.')
            return 0; /* zip-slip traversal: skip */
        if (memchr(seg, ':', slen))
            return 0; /* drive letter or alternate stream: skip */
        if (slen == 8 && memcmp(seg, "__MACOSX", 8) == 0)
            return 0; /* __MACOSX metadata segment */
        if (slen == 9 && memcmp(seg, ".DS_Store", 9) == 0)
            continue;

        if (out + slen + 2 >= relsz)
            return 0;
        if (!first)
            rel[out++] = '/';
        first = 0;
        memcpy(rel + out, seg, slen);
        out += slen;
    }
    if (out == 0)
        return 0;
    rel[out] = 0;
    (void)is_dir;
    return 1;
}

static int segment_is_macosx(const char *rel)
{
    /* Skip anything under a top-level __MACOSX folder. */
    return strncmp(rel, "__MACOSX/", 9) == 0 || strcmp(rel, "__MACOSX") == 0;
}

static int extract_entry(int fd, uint32_t data_off, uint16_t method,
                         uint32_t comp_size, uint32_t uncomp_size, uint32_t crc,
                         const char *out_path, char *err, size_t errsz)
{
    int out = -1, rc = -1;
    unsigned char *inb = NULL, *outb = NULL;
    z_stream zs;

    if (uncomp_size > MAX_UNCOMP_ENTRY)
        return set_err(err, errsz, "ZIP 内文件过大（超过 1GB）：%s", out_path);
    if (comp_size > MAX_UNCOMP_ENTRY)
        return set_err(err, errsz, "ZIP 内压缩数据异常：%s", out_path);

    out = open(out_path, O_WRONLY | O_CREAT | O_TRUNC, 0644);
    if (out < 0)
        return set_err(err, errsz, "无法创建文件：%s（%s）", out_path, strerror(errno));

    memset(&zs, 0, sizeof zs);
    if (method == 8) {
        if (inflateInit2(&zs, -MAX_WBITS) != Z_OK) {
            close(out);
            unlink(out_path);
            return set_err(err, errsz, "解压器初始化失败");
        }
    } else if (method != 0) {
        close(out);
        unlink(out_path);
        return set_err(err, errsz, "不支持该 ZIP 压缩格式（method=%u）：%s", method, out_path);
    }

    inb = (unsigned char *)malloc(CHUNK);
    outb = (unsigned char *)malloc(CHUNK);
    if (!inb || !outb) {
        set_err(err, errsz, "内存不足，无法解压");
        goto done;
    }

    uint32_t crc_calc = (uint32_t)crc32(0L, Z_NULL, 0);
    uint64_t produced = 0, consumed = 0;
    uint32_t left = comp_size;

    while (left > 0) {
        uint32_t want = left > CHUNK ? CHUNK : left;
        if (pread_full(fd, inb, want, (off_t)data_off + (off_t)consumed) != 0) {
            set_err(err, errsz, "读取 ZIP 数据失败（文件可能被截断）");
            goto done;
        }
        consumed += want;
        left -= want;

        if (method == 0) {
            if (write_full(out, inb, want) != 0) {
                set_err(err, errsz, "写入游戏文件失败：%s（磁盘空间不足？）", out_path);
                goto done;
            }
            crc_calc = (uint32_t)crc32(crc_calc, inb, want);
            produced += want;
        } else {
            zs.next_in = inb;
            zs.avail_in = want;
            for (;;) {
                zs.next_out = outb;
                zs.avail_out = CHUNK;
                int zr = inflate(&zs, Z_NO_FLUSH);
                if (zr != Z_OK && zr != Z_STREAM_END) {
                    set_err(err, errsz, "ZIP 解压数据损坏（deflate 错误）");
                    goto done;
                }
                uint32_t have = CHUNK - zs.avail_out;
                if (have) {
                    if (write_full(out, outb, have) != 0) {
                        set_err(err, errsz, "写入游戏文件失败：%s（磁盘空间不足？）", out_path);
                        goto done;
                    }
                    crc_calc = (uint32_t)crc32(crc_calc, outb, have);
                    produced += have;
                    if (produced > uncomp_size) {
                        set_err(err, errsz, "ZIP 解压大小异常（数据损坏）");
                        goto done;
                    }
                }
                if (zr == Z_STREAM_END)
                    break;
                if (zs.avail_in == 0 && zs.avail_out != 0)
                    break; /* all input consumed and output fully drained */
            }
        }
    }

    if (produced != (uint64_t)uncomp_size || crc_calc != crc) {
        set_err(err, errsz, "ZIP 文件校验失败（CRC 不符）：%s", out_path);
        goto done;
    }
    rc = 0;

done:
    if (method == 8)
        inflateEnd(&zs);
    free(inb);
    free(outb);
    close(out);
    if (rc != 0)
        unlink(out_path);
    return rc;
}

int daytona_extract_zip(const char *zip_path, const char *dst_dir,
                        char *err, size_t errsz)
{
    int fd = -1;
    unsigned char *hdr = NULL;
    uint64_t fsize = 0;
    uint32_t cd_off = 0;
    uint16_t count = 0;
    int files = 0;

    if (err && errsz)
        err[0] = 0;
    if (!zip_path || !*zip_path || !dst_dir || !*dst_dir)
        return set_err(err, errsz, "ZIP 路径为空");

    fd = open(zip_path, O_RDONLY);
    if (fd < 0)
        return set_err(err, errsz, "无法打开 ZIP 文件（%s）", strerror(errno));
    off_t end = lseek(fd, 0, SEEK_END);
    if (end < 22) {
        set_err(err, errsz, "不是有效的 ZIP 文件（文件太小）");
        goto fail;
    }
    fsize = (uint64_t)end;

    /* Find EOCD (0x06054b50) scanning back over the trailing comment. */
    {
        uint32_t tail = fsize < (22 + 65535) ? (uint32_t)fsize : (22 + 65535);
        unsigned char *buf = (unsigned char *)malloc(tail);
        if (!buf) {
            set_err(err, errsz, "内存不足");
            goto fail;
        }
        off_t tail_off = (off_t)(fsize - tail);
        if (pread_full(fd, buf, tail, tail_off) != 0) {
            free(buf);
            set_err(err, errsz, "读取 ZIP 末尾失败");
            goto fail;
        }
        int found = 0;
        for (int64_t i = (int64_t)tail - 22; i >= 0; --i) {
            uint16_t clen;
            if (buf[i] != 'P' || buf[i + 1] != 'K' || buf[i + 2] != 5 || buf[i + 3] != 6)
                continue;
            clen = rd16(buf + i + 20);
            if ((uint64_t)(tail_off + i) + 22u + clen != fsize)
                continue;
            count = rd16(buf + i + 10);
            uint16_t disk = rd16(buf + i + 4), cddisk = rd16(buf + i + 6);
            uint16_t disk_count = rd16(buf + i + 8);
            cd_off = rd32(buf + i + 16);
            if (disk != 0 || cddisk != 0 || disk_count != count) {
                free(buf);
                set_err(err, errsz, "不支持多卷分卷 ZIP，请合并为单个 ZIP");
                goto fail;
            }
            if (count == 0xffff || cd_off == 0xffffffffu) {
                free(buf);
                set_err(err, errsz, "不支持 ZIP64 格式，请用普通 ZIP 重新压缩");
                goto fail;
            }
            found = 1;
            break;
        }
        free(buf);
        if (!found) {
            set_err(err, errsz, "不是有效的 ZIP 压缩包（找不到目录尾记录）");
            goto fail;
        }
    }

    if (count == 0) {
        set_err(err, errsz, "ZIP 压缩包是空的");
        goto fail;
    }

    if (mkdir_p(dst_dir) != 0) {
        set_err(err, errsz, "无法创建目标目录：%s（%s）", dst_dir, strerror(errno));
        goto fail;
    }

    hdr = (unsigned char *)malloc(46);
    if (!hdr) {
        set_err(err, errsz, "内存不足");
        goto fail;
    }

    uint32_t pos = cd_off;
    for (unsigned idx = 0; idx < count; ++idx) {
        if ((uint64_t)pos + 46 > fsize || pread_full(fd, hdr, 46, pos) != 0 ||
            memcmp(hdr, "PK\1\2", 4) != 0) {
            set_err(err, errsz, "ZIP 中央目录损坏（条目 %u）", idx);
            goto fail;
        }
        uint16_t flags = rd16(hdr + 8);
        uint16_t method = rd16(hdr + 10);
        uint32_t crc = rd32(hdr + 16);
        uint32_t comp_size = rd32(hdr + 20);
        uint32_t uncomp_size = rd32(hdr + 24);
        uint16_t fn_len = rd16(hdr + 28);
        uint16_t ex_len = rd16(hdr + 30);
        uint16_t cm_len = rd16(hdr + 32);
        uint32_t ext_attr = rd32(hdr + 38);
        uint32_t lho = rd32(hdr + 42);
        uint32_t next = pos + 46u + fn_len + ex_len + cm_len;

        if ((uint64_t)next > fsize) {
            set_err(err, errsz, "ZIP 条目长度越界");
            goto fail;
        }
        unsigned char *rawname = (unsigned char *)malloc(fn_len ? fn_len : 1);
        if (!rawname) {
            set_err(err, errsz, "内存不足");
            goto fail;
        }
        if (fn_len && pread_full(fd, rawname, fn_len, (off_t)pos + 46) != 0) {
            free(rawname);
            set_err(err, errsz, "读取 ZIP 文件名失败");
            goto fail;
        }

        char rel[1024];
        int is_dir = (fn_len && (rawname[fn_len - 1] == '/' || rawname[fn_len - 1] == '\\')) ||
                     ((ext_attr & 0170000u) == 0040000u);
        int symlink = ((ext_attr & 0170000u) == 0120000u);

        int keep = !symlink && entry_rel_path(rawname, fn_len, is_dir, rel, sizeof rel) &&
                   !segment_is_macosx(rel);
        free(rawname);

        if (keep) {
            char out_path[2048];
            if (snprintf(out_path, sizeof out_path, "%s/%s", dst_dir, rel) >= (int)sizeof out_path) {
                set_err(err, errsz, "文件路径过长");
                goto fail;
            }
            if (is_dir) {
                if (mkdir_p(out_path) != 0) {
                    set_err(err, errsz, "无法创建目录：%s", out_path);
                    goto fail;
                }
            } else {
                /* Make parent directory of the file. */
                char parent[2048];
                snprintf(parent, sizeof parent, "%s", out_path);
                char *slash = strrchr(parent, '/');
                if (slash) {
                    *slash = 0;
                    if (mkdir_p(parent) != 0) {
                        set_err(err, errsz, "无法创建目录：%s", parent);
                        goto fail;
                    }
                }
                if (flags & 1u) {
                    set_err(err, errsz, "ZIP 含加密文件，请先解压后再导入文件夹");
                    goto fail;
                }
                /* Read local header to compute data offset from its fields. */
                unsigned char lh[30];
                if ((uint64_t)lho + 30 > fsize || pread_full(fd, lh, 30, (off_t)lho) != 0 ||
                    memcmp(lh, "PK\3\4", 4) != 0) {
                    set_err(err, errsz, "ZIP 本地文件头损坏");
                    goto fail;
                }
                uint16_t lfn = rd16(lh + 26), lex = rd16(lh + 28);
                uint32_t data_off = lho + 30u + lfn + lex;
                if ((uint64_t)data_off + comp_size > fsize) {
                    set_err(err, errsz, "ZIP 数据块越界（文件不完整）");
                    goto fail;
                }
                if (extract_entry(fd, data_off, method, comp_size, uncomp_size,
                                  crc, out_path, err, errsz) != 0) {
                    goto fail;
                }
                files++;
            }
        }

        pos = next;
    }

    free(hdr);
    close(fd);
    if (files <= 0) {
        set_err(err, errsz, "ZIP 里没有可用的文件（可能只有空目录）");
        return -1;
    }
    return files;

fail:
    free(hdr);
    if (fd >= 0)
        close(fd);
    return -1;
}
