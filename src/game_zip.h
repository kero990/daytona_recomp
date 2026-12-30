#ifndef DAYTONA_GAME_ZIP_H
#define DAYTONA_GAME_ZIP_H

#include <stddef.h>

/*
 * Extract a classic ZIP archive into dst_dir.
 *
 * Supported methods: stored (0) and deflate (8), with CRC32 verification of
 * every file. Entry names are normalised (\ -> /, leading '/' stripped);
 * drive letters, ".." segments and symlinks are skipped so nothing is ever
 * written outside dst_dir, and __MACOSX / .DS_Store junk entries are ignored.
 *
 * Returns the number of files extracted (> 0) on success, or -1 on failure
 * with a short UTF-8 message (Chinese, no 4-byte codepoints so it is also safe
 * for JNI NewStringUTF) written to err (size errsz, may be NULL/0).
 */
int daytona_extract_zip(const char *zip_path, const char *dst_dir,
                        char *err, size_t errsz);

#endif /* DAYTONA_GAME_ZIP_H */
