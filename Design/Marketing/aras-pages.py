"""Render the Aras website pages from Release/AppStore Markdown."""
from html import escape
from pathlib import Path
import re

here = Path(__file__).resolve().parent
source = here.parents[1] / "Release" / "AppStore"

def block(text):
    text = escape(text)
    if text.startswith("# "):
        return f"<h1>{text[2:]}<span>.</span></h1>"
    if text.startswith("## "):
        return f"<h2>{text[3:]}</h2>"
    if text.startswith("Last updated"):
        return f'<p class="updated">{text}</p>'
    text = re.sub(r"\*\*(.+?)\*\*", r"<strong>\1</strong>", text)
    text = re.sub(r"`([^`]+)`", r"<code>\1</code>", text)
    text = re.sub(r"\[([^\]]+)\]\(((?:https://|mailto:)[^)]+)\)", r'<a href="\2">\1</a>', text)
    return f"<p>{text}</p>"

for slug, label in [("privacy","Privacy policy"), ("support","Support")]:
    copy = (source / (slug.title()+".md")).read_text().strip()
    body = "\n  ".join(block(p) for p in copy.split("\n\n"))
    (here / (slug+".html")).write_text(f"""<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width,initial-scale=1">
  <title>{label} — Aras</title>
  <link rel="canonical" href="https://aras.faiz.fyi/{slug}">
  <link rel="icon" href="/icon.png">
  <link rel="stylesheet" href="/minimal.css">
  <link rel="stylesheet" href="/aras-pages.css">
</head>
<body class="aras-page">
<main>
  <a class="brand" href="/"><img src="/icon.png" alt="">Aras</a>
  {body}
  <footer class="aras-links"><a href="/">Home</a><a href="/support">Support</a><a href="/privacy">Privacy policy</a></footer>
</main>
</body>
</html>
""")
