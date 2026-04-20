#!/usr/bin/env bash
# =============================================================================
# generate_podcast_rss.sh
# Generates a podcast-compatible RSS 2.0 feed from audio files in a directory.
# Compatible with Apple Podcasts, Pocket Casts, Overcast, etc.
# Usage: ./generate_podcast_rss.sh [OPTIONS]
# =============================================================================

set -euo pipefail

# ---------------------------------------------------------------------------
# Default configuration — override with flags or by editing these values
# ---------------------------------------------------------------------------
AUDIO_DIR="."
OUTPUT_FILE="feed.xml"
BASE_URL=""                          # e.g. https://example.com/podcasts
PODCAST_TITLE="My Podcast"
PODCAST_DESCRIPTION="Auto-generated podcast feed"
PODCAST_AUTHOR="Unknown Author"
PODCAST_EMAIL=""                     # author@example.com (optional)
PODCAST_IMAGE=""                     # full URL to cover art (optional)
PODCAST_LANGUAGE="en"
PODCAST_CATEGORY="Technology"        # Apple Podcasts category
PODCAST_EXPLICIT="false"             # true | false
SORT_ORDER="name"                    # name | date | reverse-name | reverse-date

# Supported audio extensions (case-insensitive)
AUDIO_EXTENSIONS=("mp3" "m4a" "ogg" "wav" "flac" "aac" "opus" "mp4" "m4b")

# ---------------------------------------------------------------------------
# Helper: print usage
# ---------------------------------------------------------------------------
usage() {
  cat <<EOF
Usage: $(basename "$0") [OPTIONS]

Options:
  -d DIR          Directory containing audio files (default: current dir)
  -o FILE         Output RSS file (default: feed.xml)
  -u URL          Base URL where files are hosted (REQUIRED for podcast apps)
                  e.g. https://example.com/podcasts
  -t TITLE        Podcast title (default: "My Podcast")
  -D DESC         Podcast description
  -a AUTHOR       Author name
  -e EMAIL        Author email
  -i IMAGE_URL    Podcast cover image URL (1400x1400 recommended)
  -l LANG         Language code (default: en)
  -c CATEGORY     Apple Podcasts category (default: Technology)
  -x              Mark podcast as explicit
  -s SORT         Sort order: name|date|reverse-name|reverse-date (default: name)
  -h              Show this help

Examples:
  # Minimal usage (serves files from current dir):
  ./generate_podcast_rss.sh -u https://example.com/audio

  # Full example:
  ./generate_podcast_rss.sh \\
    -d /path/to/audio \\
    -o feed.xml \\
    -u https://example.com/podcasts \\
    -t "My Show" \\
    -D "Weekly episodes about stuff" \\
    -a "Jane Doe" \\
    -e jane@example.com \\
    -i https://example.com/cover.jpg \\
    -c "Society & Culture" \\
    -s date

Notes:
  - Audio files are discovered recursively if you use a glob, or just the
    top-level of DIR by default.
  - File metadata (duration, size, MIME type) is extracted automatically
    when ffprobe (ffmpeg) is available.
  - Episode titles are derived from filenames (underscores/hyphens → spaces).
  - Items are numbered in feed order, which podcast apps use for playback.
EOF
  exit 0
}

# ---------------------------------------------------------------------------
# Parse arguments
# ---------------------------------------------------------------------------
EXPLICIT_FLAG=false
while getopts "d:o:u:t:D:a:e:i:l:c:xs:h" opt; do
  case $opt in
    d) AUDIO_DIR="$OPTARG" ;;
    o) OUTPUT_FILE="$OPTARG" ;;
    u) BASE_URL="${OPTARG%/}" ;;   # strip trailing slash
    t) PODCAST_TITLE="$OPTARG" ;;
    D) PODCAST_DESCRIPTION="$OPTARG" ;;
    a) PODCAST_AUTHOR="$OPTARG" ;;
    e) PODCAST_EMAIL="$OPTARG" ;;
    i) PODCAST_IMAGE="$OPTARG" ;;
    l) PODCAST_LANGUAGE="$OPTARG" ;;
    c) PODCAST_CATEGORY="$OPTARG" ;;
    x) EXPLICIT_FLAG=true ;;
    s) SORT_ORDER="$OPTARG" ;;
    h) usage ;;
    *) echo "Unknown option: -$OPTARG" >&2; usage ;;
  esac
done

[[ "$EXPLICIT_FLAG" == true ]] && PODCAST_EXPLICIT="true"

# ---------------------------------------------------------------------------
# Validate
# ---------------------------------------------------------------------------
if [[ ! -d "$AUDIO_DIR" ]]; then
  echo "ERROR: Audio directory not found: $AUDIO_DIR" >&2
  exit 1
fi

if [[ -z "$BASE_URL" ]]; then
  echo "WARNING: No base URL provided (-u). Podcast apps need a public URL to stream files."
  echo "         Feed will use relative paths which won't work in most podcast apps."
  echo "         Re-run with: -u https://your-server.com/path"
  echo ""
fi

# ---------------------------------------------------------------------------
# Utility functions
# ---------------------------------------------------------------------------

# Escape XML special characters
xml_escape() {
  local s="$1"
  s="${s//&/&amp;}"
  s="${s//</&lt;}"
  s="${s//>/&gt;}"
  s="${s//\"/&quot;}"
  s="${s//\'/&apos;}"
  echo "$s"
}

# Convert filename to human-readable title
filename_to_title() {
  local f
  f="$(basename "$1")"          # strip path
  f="${f%.*}"                   # strip extension
  f="${f//_/ }"                 # underscores → spaces
  f="${f//-/ }"                 # hyphens → spaces
  # Title-case: capitalise first letter of each word
  echo "$f" | awk '{for(i=1;i<=NF;i++) $i=toupper(substr($i,1,1)) tolower(substr($i,2)); print}'
}

# Get MIME type for audio file
get_mime_type() {
  local ext="${1##*.}"
  ext="${ext,,}"   # lowercase
  case "$ext" in
    mp3)  echo "audio/mpeg" ;;
    m4a)  echo "audio/x-m4a" ;;
    m4b)  echo "audio/x-m4b" ;;
    mp4)  echo "audio/mp4" ;;
    ogg)  echo "audio/ogg" ;;
    wav)  echo "audio/wav" ;;
    flac) echo "audio/flac" ;;
    aac)  echo "audio/aac" ;;
    opus) echo "audio/opus" ;;
    *)    echo "audio/mpeg" ;;
  esac
}

# Get file duration as HH:MM:SS using ffprobe (falls back to "0:00:00")
get_duration() {
  if command -v ffprobe &>/dev/null; then
    local secs
    secs=$(ffprobe -v error -show_entries format=duration \
           -of default=noprint_wrappers=1:nokey=1 "$1" 2>/dev/null || echo "0")
    secs="${secs%%.*}"   # integer seconds
    printf "%d:%02d:%02d" $((secs/3600)) $(( (secs%3600)/60 )) $((secs%60))
  else
    echo "0:00:00"
  fi
}

# RFC-2822 date string for a file (modification time)
get_pub_date() {
  if date --version &>/dev/null 2>&1; then
    # GNU date
    date -R -d "@$(stat -c %Y "$1" 2>/dev/null || echo 0)"
  else
    # BSD/macOS date
    local mtime
    mtime=$(stat -f %m "$1" 2>/dev/null || echo 0)
    date -R -r "$mtime"
  fi
}

# Get file size in bytes
get_file_size() {
  if stat --version &>/dev/null 2>&1; then
    stat -c %s "$1" 2>/dev/null || echo 0   # GNU
  else
    stat -f %z "$1" 2>/dev/null || echo 0   # BSD
  fi
}

# Build a simple GUID from file path
make_guid() {
  # Use md5/sha1 if available, otherwise fall back to filename
  if command -v md5sum &>/dev/null; then
    echo "$1" | md5sum | cut -d' ' -f1
  elif command -v md5 &>/dev/null; then
    echo "$1" | md5
  else
    echo "$(xml_escape "$(basename "$1")")-guid"
  fi
}

# ---------------------------------------------------------------------------
# Discover audio files
# ---------------------------------------------------------------------------
echo "Scanning: $AUDIO_DIR"

# Build find command for all extensions
FIND_ARGS=("$AUDIO_DIR" "-maxdepth" "1" "-type" "f")
EXT_ARGS=()
for ext in "${AUDIO_EXTENSIONS[@]}"; do
  EXT_ARGS+=("-o" "-iname" "*.${ext}")
done
# First element is -o, so we wrap with \( \)
FIND_EXPR=("(" "${EXT_ARGS[@]:1}" ")")   # drop leading -o

mapfile -t AUDIO_FILES < <(find "${FIND_ARGS[@]}" "${FIND_EXPR[@]}" -print 2>/dev/null | sort)

if [[ ${#AUDIO_FILES[@]} -eq 0 ]]; then
  echo "ERROR: No audio files found in: $AUDIO_DIR" >&2
  exit 1
fi

echo "Found ${#AUDIO_FILES[@]} audio file(s)."

# ---------------------------------------------------------------------------
# Sort
# ---------------------------------------------------------------------------
case "$SORT_ORDER" in
  date)
    mapfile -t AUDIO_FILES < <(
      for f in "${AUDIO_FILES[@]}"; do
        echo "$(get_file_size "$f" 2>/dev/null || stat -c %Y "$f" 2>/dev/null || echo 0) $f"
      done | sort -n | awk '{print $2}'
    )
    # Use modification time for true date sort
    mapfile -t AUDIO_FILES < <(
      for f in "${AUDIO_FILES[@]}"; do
        if stat --version &>/dev/null 2>&1; then
          echo "$(stat -c %Y "$f") $f"
        else
          echo "$(stat -f %m "$f") $f"
        fi
      done | sort -n | awk '{$1=""; print substr($0,2)}'
    )
    ;;
  reverse-name)
    mapfile -t AUDIO_FILES < <(printf '%s\n' "${AUDIO_FILES[@]}" | sort -r)
    ;;
  reverse-date)
    mapfile -t AUDIO_FILES < <(
      for f in "${AUDIO_FILES[@]}"; do
        if stat --version &>/dev/null 2>&1; then
          echo "$(stat -c %Y "$f") $f"
        else
          echo "$(stat -f %m "$f") $f"
        fi
      done | sort -rn | awk '{$1=""; print substr($0,2)}'
    )
    ;;
  *)   # name (default, already sorted by find|sort)
    ;;
esac

# ---------------------------------------------------------------------------
# Build RSS
# ---------------------------------------------------------------------------
NOW_RFC2822=$(date -R 2>/dev/null || date)

# Channel image block
IMAGE_BLOCK=""
if [[ -n "$PODCAST_IMAGE" ]]; then
  IMAGE_BLOCK="
    <image>
      <url>$(xml_escape "$PODCAST_IMAGE")</url>
      <title>$(xml_escape "$PODCAST_TITLE")</title>
      <link>$(xml_escape "${BASE_URL:-http://localhost}")</link>
    </image>
    <itunes:image href=\"$(xml_escape "$PODCAST_IMAGE")\" />"
fi

# Managing editor
EDITOR_BLOCK=""
if [[ -n "$PODCAST_EMAIL" ]]; then
  EDITOR_BLOCK="<managingEditor>$(xml_escape "$PODCAST_EMAIL") ($(xml_escape "$PODCAST_AUTHOR"))</managingEditor>"
  ITUNES_OWNER="
    <itunes:owner>
      <itunes:name>$(xml_escape "$PODCAST_AUTHOR")</itunes:name>
      <itunes:email>$(xml_escape "$PODCAST_EMAIL")</itunes:email>
    </itunes:owner>"
else
  ITUNES_OWNER=""
fi

# Write header
cat > "$OUTPUT_FILE" <<XML
<?xml version="1.0" encoding="UTF-8"?>
<rss version="2.0"
  xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd"
  xmlns:content="http://purl.org/rss/1.0/modules/content/"
  xmlns:atom="http://www.w3.org/2005/Atom">

  <channel>
    <title>$(xml_escape "$PODCAST_TITLE")</title>
    <link>$(xml_escape "${BASE_URL:-http://localhost}")</link>
    <description>$(xml_escape "$PODCAST_DESCRIPTION")</description>
    <language>$(xml_escape "$PODCAST_LANGUAGE")</language>
    <lastBuildDate>$NOW_RFC2822</lastBuildDate>
    $EDITOR_BLOCK
    $IMAGE_BLOCK
    $ITUNES_OWNER

    <!-- iTunes / Apple Podcasts tags -->
    <itunes:author>$(xml_escape "$PODCAST_AUTHOR")</itunes:author>
    <itunes:summary>$(xml_escape "$PODCAST_DESCRIPTION")</itunes:summary>
    <itunes:explicit>$(xml_escape "$PODCAST_EXPLICIT")</itunes:explicit>
    <itunes:category text="$(xml_escape "$PODCAST_CATEGORY")" />
    <itunes:type>serial</itunes:type>

XML

# Write one <item> per audio file
EPISODE_NUM=1
for FILEPATH in "${AUDIO_FILES[@]}"; do
  FILENAME="$(basename "$FILEPATH")"
  TITLE="$(filename_to_title "$FILENAME")"
  MIME="$(get_mime_type "$FILENAME")"
  SIZE="$(get_file_size "$FILEPATH")"
  DURATION="$(get_duration "$FILEPATH")"
  PUB_DATE="$(get_pub_date "$FILEPATH")"
  GUID="$(make_guid "$FILEPATH")"

  if [[ -n "$BASE_URL" ]]; then
    ENCLOSURE_URL="${BASE_URL}/$(python3 -c "import urllib.parse,sys; print(urllib.parse.quote(sys.argv[1]))" "$FILENAME" 2>/dev/null || echo "$FILENAME")"
  else
    ENCLOSURE_URL="$FILENAME"
  fi

  echo "  [${EPISODE_NUM}] $TITLE ($DURATION)"

  cat >> "$OUTPUT_FILE" <<XML
    <item>
      <title>$(xml_escape "$TITLE")</title>
      <description>$(xml_escape "$TITLE") — Episode $EPISODE_NUM of $(xml_escape "$PODCAST_TITLE")</description>
      <pubDate>$PUB_DATE</pubDate>
      <guid isPermaLink="false">$GUID</guid>
      <enclosure url="$(xml_escape "$ENCLOSURE_URL")" length="$SIZE" type="$MIME" />
      <itunes:title>$(xml_escape "$TITLE")</itunes:title>
      <itunes:duration>$DURATION</itunes:duration>
      <itunes:episode>$EPISODE_NUM</itunes:episode>
      <itunes:episodeType>full</itunes:episodeType>
      <itunes:explicit>$(xml_escape "$PODCAST_EXPLICIT")</itunes:explicit>
    </item>

XML

  ((EPISODE_NUM++))
done

# Close feed
cat >> "$OUTPUT_FILE" <<XML
  </channel>
</rss>
XML

echo ""
echo "✅ RSS feed written to: $OUTPUT_FILE"
echo "   Episodes : $((EPISODE_NUM - 1))"
echo "   Feed URL : ${BASE_URL:-(no base URL set)}/${OUTPUT_FILE}"
echo ""
echo "Next steps:"
echo "  1. Upload $OUTPUT_FILE and your audio files to your web server."
echo "  2. Subscribe to the feed URL in any podcast app."
echo "  3. Make sure your server sets Content-Type: application/rss+xml for .xml files."
