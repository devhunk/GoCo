#ifndef TAGLIB_CONFIG_H
#define TAGLIB_CONFIG_H

/* Compiler supports __builtin_bswap{16,32,64} on Apple platforms. */
#define HAVE_GCC_BYTESWAP 1

/* Apple SDKs provide zlib via -lz. */
#define HAVE_ZLIB 1

#endif
