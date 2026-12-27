"""Unified file previews for review, never used as the content to save."""
import difflib


def _lines(text):
    lines = text.splitlines(keepends=True)
    if lines and not text.endswith(('\n','\r')):
        # Keep the marker with the unterminated line so it never counts as a file line.
        lines[-1] += '\n\\ 마지막 줄에 줄바꿈 없음\n'
    return lines


def file_diff(before,after,fromfile,tofile):
    return difflib.unified_diff(_lines(before),_lines(after),fromfile,tofile)
