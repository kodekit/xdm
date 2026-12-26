#!/bin/sh
# Builds the small FFmpeg that ships with XDM, from source, into vendor/ffmpeg.
#
# It can take apart and put together every container and codec XDM deals with, and encode MP3 and AAC.
# It has no network access and cannot encode video. LGPL parts only. The two "detect" filters serve the
# tests, which use them to measure whether picture and sound still fit together.
set -eu
cd "$(dirname "$0")/.."

FFMPEG=9.1
FFMPEG_SHA=1a4d394ae63d190a526cd052eb4415c156b5c5e2df37efab41a7de0b8fde2433
LAME=3.100
LAME_SHA=ddfe36cab873794038ae2c1210557ad34857a4b6bdc515785d1da9e175b1da1e

OUT="$PWD/vendor/ffmpeg"
WORK="${XDM_BUILD_DIR:-$PWD/vendor/build}"
PREFIX="$WORK/prefix"
STAMP="$FFMPEG-$LAME-$(cksum < "$0" | cut -d' ' -f1)-$(uname -s)-${ARCH:-$(uname -m)}"
if [ -x "$OUT/ffmpeg" ] && [ "$(cat "$OUT/stamp" 2>/dev/null)" = "$STAMP" ]; then echo "FFmpeg $FFMPEG is already built."; exit 0; fi

mkdir -p "$WORK" "$PREFIX" "$OUT"
JOBS=$(getconf _NPROCESSORS_ONLN)
if [ "$(uname)" = Darwin ]; then
  export MACOSX_DEPLOYMENT_TARGET=13.0
  TARGET="-arch ${ARCH:-x86_64}"
  sum() { shasum -a 256 "$1" | cut -d' ' -f1; }
else
  TARGET=""
  sum() { sha256sum "$1" | cut -d' ' -f1; }
fi

fetch() { # url file sha256
  [ -f "$WORK/$2" ] && [ "$(sum "$WORK/$2")" = "$3" ] && return
  curl -fsSL --retry 5 --retry-all-errors -o "$WORK/$2" "$1"
  [ "$(sum "$WORK/$2")" = "$3" ] || { echo "Checksum mismatch: $2" >&2; exit 1; }
}
fetch "https://downloads.sourceforge.net/project/lame/lame/$LAME/lame-$LAME.tar.gz" lame.tar.gz $LAME_SHA
fetch "https://ffmpeg.org/releases/ffmpeg-$FFMPEG.tar.xz" ffmpeg.tar.xz $FFMPEG_SHA
rm -rf "$WORK/lame-$LAME" "$WORK/ffmpeg-$FFMPEG"
tar -xzf "$WORK/lame.tar.gz" -C "$WORK"
tar -xJf "$WORK/ffmpeg.tar.xz" -C "$WORK"

echo "Building LAME $LAME"
(
  cd "$WORK/lame-$LAME"
  # A symbol this release lists but no longer defines, which Apple's linker refuses.
  sed -i.orig '/lame_init_old/d' include/libmp3lame.sym
  CFLAGS="-O2 $TARGET -Wno-error" ./configure --prefix="$PREFIX" --disable-shared --enable-static --disable-frontend --disable-decoder --disable-gtktest
  make -j"$JOBS"
  make install
) > "$WORK/lame.log" 2>&1 || { tail -40 "$WORK/lame.log"; exit 1; }

echo "Building FFmpeg $FFMPEG"
(
  cd "$WORK/ffmpeg-$FFMPEG"
  ./configure --prefix="$PREFIX" --pkg-config-flags=--static --extra-cflags="-I$PREFIX/include $TARGET" --extra-ldflags="-L$PREFIX/lib $TARGET" \
    --disable-everything --disable-autodetect --disable-doc --disable-debug --disable-network --disable-ffplay --disable-avdevice \
    --disable-x86asm --enable-small --enable-zlib \
    --enable-protocol=file,pipe,concat,subfile,data,crypto \
    --enable-demuxer=mov,matroska,mpegts,aac,mp3,ac3,eac3,flac,ogg,wav,hls,concat,flv,webvtt,srt,ass,image2,image_jpeg_pipe,image_png_pipe,image_webp_pipe,ffmetadata \
    --enable-muxer=mp4,mov,ipod,matroska,webm,mpegts,mp3,adts,ogg,opus,flac,wav,srt,webvtt,ass,null,image2,ffmetadata \
    --enable-parser=h264,hevc,av1,vp8,vp9,mpegvideo,aac,aac_latm,ac3,opus,mpegaudio,vorbis,flac,mjpeg,png \
    --enable-bsf=aac_adtstoasc,h264_mp4toannexb,hevc_mp4toannexb,extract_extradata,vp9_superframe,vp9_superframe_split,vp9_raw_reorder,av1_frame_merge,av1_frame_split,av1_metadata,h264_metadata,hevc_metadata,setts,null,opus_metadata,pgs_frame_merge \
    --enable-decoder=h264,hevc,vp9,mpeg2video,mp2,aac,aac_latm,opus,vorbis,mp3,mp3float,ac3,eac3,flac,pcm_s16le,webvtt,subrip,srt,ass,ssa,movtext,mjpeg,png,webp \
    --enable-encoder=libmp3lame,aac,flac,pcm_s16le,wrapped_avframe,movtext,subrip,srt,webvtt,ass,mjpeg,png \
    --enable-filter=aresample,aformat,anull,null,format,scale,atrim,trim,concat,asetpts,setpts,blackdetect,silencedetect --enable-swscale --enable-libmp3lame
  make -j"$JOBS" ffmpeg ffprobe
) > "$WORK/ffmpeg.log" 2>&1 || { tail -40 "$WORK/ffmpeg.log"; exit 1; }

cp "$WORK/ffmpeg-$FFMPEG/ffmpeg" "$WORK/ffmpeg-$FFMPEG/ffprobe" "$OUT/"
strip "$OUT/ffmpeg" "$OUT/ffprobe"
cp "$WORK/ffmpeg-$FFMPEG/COPYING.LGPLv2.1" "$OUT/LICENSE-FFmpeg.txt"
cp "$WORK/lame-$LAME/COPYING" "$OUT/LICENSE-LAME.txt"
"$OUT/ffmpeg" -hide_banner -version | head -1
echo "$STAMP" > "$OUT/stamp"
ls -l "$OUT/ffmpeg" "$OUT/ffprobe"
