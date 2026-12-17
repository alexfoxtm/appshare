#!/bin/zsh
# Builds the hardware harness twice, from the real files (compiling never touches the encoder;
# running the result does, so run it only through verify-hardware.sh):
#   .build/encoder-check/harness-base   the base commit's HEVCEncoder (ENCODER_CHECK_BASE, default
#                                       4fe37d4, encoder-recovery: one frame inside), from git archive
#   .build/encoder-check/harness-new    this working tree's HEVCEncoder, EncoderMailbox and
#                                       EncoderSlowState
# Each standalone encoder copy reports the timestamp from the same output sample as the picture.
set -eu
ROOT=${0:A:h:h:h:h}
OUT=$ROOT/.build/encoder-check
BASE=${ENCODER_CHECK_BASE:-4fe37d4}
mkdir -p $OUT
base_tree=$OUT/tree-$BASE
if [[ ! -f $base_tree/Sources/SillHost/HEVCEncoder.swift ]]; then
  repo=$(git -C $ROOT rev-parse --show-toplevel)
  archive_tree=$BASE
  if git -C $repo cat-file -e "$BASE:vendor/sill/Sources/SillHost/HEVCEncoder.swift" 2>/dev/null; then
    archive_tree=$BASE:vendor/sill
  fi
  rm -rf $base_tree; mkdir -p $base_tree
  git -C $repo archive $archive_tree | tar -x -C $base_tree
fi
build() {   # NAME TREE
  local name=$1 tree=$2
  local d=$OUT/harness-src-$name; rm -rf $d; mkdir -p $d
  awk '
    /^import StreamProtocol$/ { next }
    /^    var onEncoded:/ {
      print "    var harnessOnEncoded: ((Bool, CMTime) -> Void)?"
      declarations++
    }
    /^        onEncoded\?\(data, isKey, ps\)$/ {
      print "        harnessOnEncoded?(isKey, CMSampleBufferGetPresentationTimeStamp(sb))"
      deliveries++
    }
    /^                self\.onEncoded\?\(output\.data, output\.isKeyframe, output\.parameterSets[,)]/ {
      print "                self.harnessOnEncoded?(output.isKeyframe, CMSampleBufferGetPresentationTimeStamp(sample))"
      deliveries++
    }
    { print }
    END { if (declarations != 1 || deliveries != 1) exit 1 }
  ' $tree/Sources/SillHost/HEVCEncoder.swift > $d/HEVCEncoder.swift || {
    echo "encoder output hook did not match $name"
    exit 1
  }
  local extra=()
  [[ -f $tree/Sources/SillHost/EncoderMailbox.swift ]] && extra+=($tree/Sources/SillHost/EncoderMailbox.swift)
  [[ -f $tree/Sources/SillHost/EncoderSlowState.swift ]] && extra+=($tree/Sources/SillHost/EncoderSlowState.swift)
  if [[ -f $tree/Sources/SillHost/LinkJudge.swift ]]; then
    sed '/^import StreamProtocol$/d' $tree/Sources/SillHost/LinkJudge.swift > $d/LinkJudge.swift
    extra+=($d/LinkJudge.swift)
  fi
  # An encoder that names the verified-surface sample of each frame (onEncoded's fourth argument)
  # compiles with the type and what it reads.
  if grep -q 'VirtualDesktopMode.Sample' $d/HEVCEncoder.swift; then
    extra+=($tree/Sources/SillHost/VirtualDesktopMode.swift $tree/Sources/SillHost/StreamRate.swift
            $tree/Sources/SillHost/DisplayTopology.swift)
  fi
  swiftc -O -package-name sill -module-name Harness -o $OUT/harness-$name \
    $ROOT/Scripts/encoder-check/harness/main.swift $d/HEVCEncoder.swift $tree/Sources/SillHost/EncoderProbe.swift \
    $tree/Sources/SillHost/Stats.swift $tree/Sources/StreamProtocol/*.swift $extra
  echo "built $OUT/harness-$name"
}
build base $base_tree
build new $ROOT
