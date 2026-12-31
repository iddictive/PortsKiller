"""Trusted bounded regex transformation helper; receives only text, never paths."""
import json
import re
import sys

def main():
    try:
        raw = sys.stdin.buffer.read(16_000_001)
        if len(raw) > 16_000_000:
            raise ValueError("Input too large.")
        data = json.loads(raw)
        pattern = re.compile(data["search"])
        if data.get("operation") == "search":
            found = []
            for n, line in enumerate(data["text"].splitlines(),1):
                if pattern.search(line):
                    found.append([n, line[:2000]])
                    if len(found) >= min(int(data["limit"]),500):
                        break
            print(json.dumps({"ok":True,"matches":found},ensure_ascii=False))
            return 0
        text, replacement, limit = data["text"], data["replacement"], int(data["limit"])
        chunks, last, size, count = [], 0, 0, 0
        for match in pattern.finditer(text):
            count += 1
            if count > 10000:
                raise ValueError("Too many regex matches.")
            piece = text[last:match.start()] + match.expand(replacement)
            size += len(piece.encode("utf-8"))
            if size > limit:
                raise ValueError("Edited content exceeds byte limit.")
            chunks.append(piece)
            last = match.end()
        chunks.append(text[last:])
        result = "".join(chunks)
        if len(result.encode("utf-8")) > limit:
            raise ValueError("Edited content exceeds byte limit.")
        print(json.dumps({"ok":True,"content":result,"replacements":count},ensure_ascii=False))
    except Exception:
        print(json.dumps({"ok":False,"error":"Invalid or oversized regex transformation."}))
        return 1
    return 0

if __name__ == "__main__":
    raise SystemExit(main())
