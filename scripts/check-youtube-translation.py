# /// script
# requires-python = ">=3.10"
# dependencies = ["youtube-transcript-api==1.2.5"]
# ///
"""Compare a public video's real English and YouTube-translated Chinese tracks.

Run with uv run scripts/check-youtube-translation.py VIDEO_ID.
Exit successfully only when YouTube delivers timed English and Chinese text.
"""

import argparse
import json
import re
import sys

from youtube_transcript_api import YouTubeTranscriptApi
from youtube_transcript_api._errors import YouTubeTranscriptApiException


def check(video_id):
    result = {"video": video_id, "provider": "youtube-transcript-api"}
    try:
        source = YouTubeTranscriptApi().list(video_id).find_transcript(["en"])
        original = source.fetch()
        result["englishCues"] = sum(bool(row.text.strip()) and row.duration > 0 for row in original)
        result["advertisedChineseLanguages"] = [
            entry.language_code for entry in source.translation_languages
            if entry.language_code.startswith("zh")
        ]
        target = next(
            (code for code in result["advertisedChineseLanguages"] if code in ("zh-Hans", "zh-CN")),
            None,
        )
        if target is None:
            result["status"] = "simplified-translation-not-advertised"
            return result
        translated = source.translate(target).fetch()
        result["translatedLanguage"] = target
        result["chineseCues"] = sum(
            bool(re.search(r"[\u3400-\u9fff]", row.text)) and row.duration > 0
            for row in translated
        )
        result["status"] = "ok" if result["englishCues"] and result["chineseCues"] else "missing-timed-text"
    except YouTubeTranscriptApiException as error:
        result["status"] = type(error).__name__
    return result


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("video_id")
    args = parser.parse_args()
    if not re.fullmatch(r"[a-zA-Z0-9_-]{11}", args.video_id):
        parser.error("expected an 11-character YouTube video ID")
    report = check(args.video_id)
    print(json.dumps(report, ensure_ascii=False))
    sys.exit(0 if report["status"] == "ok" else 1)
