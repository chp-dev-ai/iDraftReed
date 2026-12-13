"""Convert the two official fixtures to a Markdown-only JSON array for engine-samples."""
import html
import json
import re
import sys
from pathlib import Path

common = json.loads(Path(sys.argv[1]).read_text(encoding="utf-8"))
gfm = re.findall(r'<div class="example" id="example-(\d+)">.*?<code class="language-markdown">(.*?)</code>',
                 Path(sys.argv[2]).read_text(encoding="utf-8"), re.S)
if [item["example"] for item in common] != list(range(1, 653)) or [int(i) for i, _ in gfm] != list(range(1, 678)):
    sys.exit("Unexpected CommonMark or GFM example numbers")
inputs = [item["markdown"] for item in common]
inputs.extend(html.unescape(re.sub(r"</?span\b[^>]*>", "", code)) for _, code in gfm)
json.dump(inputs, sys.stdout)
