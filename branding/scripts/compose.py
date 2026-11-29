"""Composes derived artwork from branding/pulsedeck-logo.svg so the logo has a single source of truth."""
import pathlib
import re
import sys

branding = pathlib.Path(sys.argv[1])
scratch = pathlib.Path(sys.argv[2])
logo = (branding / "pulsedeck-logo.svg").read_text()
inner = re.search(r"<svg[^>]*>(.*)</svg>", logo, re.S)[1]
inner = re.sub(r"<title>.*?</title>", "", inner, flags=re.S).strip()

FONT = "-apple-system, BlinkMacSystemFont, 'Segoe UI', Helvetica, Arial, sans-serif"


def nested(x, y, size, prefix):
    # Unique gradient ids per embedded copy keep renderers from resolving the wrong definition.
    body = inner.replace('id="', f'id="{prefix}').replace("url(#", f"url(#{prefix}")
    return f'<svg x="{x}" y="{y}" width="{size}" height="{size}" viewBox="0 0 1024 1024">{body}</svg>'


def write(path, content):
    path.write_text(content + "\n")


for variant, color in (("dark", "#F2F4F8"), ("light", "#141821")):
    write(branding / f"pulsedeck-wordmark-{variant}.svg", f"""<svg xmlns="http://www.w3.org/2000/svg" width="880" height="200" viewBox="0 0 880 200">
  <title>PulseDeck</title>
  {nested(0, 0, 200, "w")}
  <text x="236" y="136" font-family="{FONT}" font-size="112" font-weight="700" letter-spacing="-2" fill="{color}">PulseDeck</text>
</svg>""")

write(branding / "social-preview.svg", f"""<svg xmlns="http://www.w3.org/2000/svg" width="1280" height="640" viewBox="0 0 1280 640">
  <title>PulseDeck</title>
  <defs>
    <linearGradient id="bg" x1="0" y1="0" x2="1" y2="1">
      <stop offset="0" stop-color="#1B2030"/>
      <stop offset="1" stop-color="#07080C"/>
    </linearGradient>
  </defs>
  <rect width="1280" height="640" fill="url(#bg)"/>
  {nested(110, 180, 280, "s")}
  <text x="450" y="300" font-family="{FONT}" font-size="104" font-weight="700" letter-spacing="-2" fill="#F2F4F8">PulseDeck</text>
  <text x="454" y="372" font-family="{FONT}" font-size="34" fill="#AEB6C6">Claude Code sessions and system load,</text>
  <text x="454" y="418" font-family="{FONT}" font-size="34" fill="#AEB6C6">floating on your desktop.</text>
  <text x="454" y="488" font-family="{FONT}" font-size="28" font-weight="600" fill="#34C759">macOS · Windows · open source</text>
</svg>""")

# Apple's icon grid: an 824 pt body centered on the 1024 pt canvas.
write(scratch / "icon-macos.svg", f"""<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024">
  {nested(100, 100, 824, "m")}
</svg>""")
