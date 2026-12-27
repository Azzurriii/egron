"""Hand-maintained service domains. Exclude multi-tenant hosting and shared CDNs."""
import json
from pathlib import Path

services = [
    ("Spotify", "Spotify", "Music", "spotify.com scdn.co spotifycdn.com"),
    ("Figma", "Figma", "Design", "figma.com"),
    ("Slack", "Salesforce", "Messaging", "slack.com slack-edge.com"),
    ("Discord", "Discord", "Messaging", "discord.com discord.gg discordapp.com"),
    ("GitHub", "Microsoft", "Development", "github.com"),
    ("GitLab", "GitLab", "Development", "gitlab.com"),
    ("Zoom", "Zoom", "Meetings", "zoom.us zoom.com"),
    ("Google", "Google", "Search", "google.com"),
    ("Gmail", "Google", "Email", "mail.google.com gmail.com"),
    ("Google Drive", "Google", "Storage", "drive.google.com"),
    ("Google Meet", "Google", "Meetings", "meet.google.com"),
    ("Google Docs", "Google", "Documents", "docs.google.com"),
    ("YouTube", "Google", "Video", "youtube.com ytimg.com googlevideo.com"),
    ("Netflix", "Netflix", "Video", "netflix.com nflxvideo.net"),
    ("Dropbox", "Dropbox", "Storage", "dropbox.com"),
    ("iCloud", "Apple", "Cloud services", "icloud.com"),
    ("Apple Music", "Apple", "Music", "music.apple.com"),
    ("App Store", "Apple", "Software", "apps.apple.com"),
    ("Microsoft Teams", "Microsoft", "Meetings", "teams.microsoft.com"),
    ("Outlook", "Microsoft", "Email", "outlook.com outlook.office.com"),
    ("ChatGPT", "OpenAI", "Assistant", "chatgpt.com"),
    ("Claude", "Anthropic", "Assistant", "claude.ai"),
    ("Signal", "Signal Foundation", "Messaging", "signal.org"),
    ("WhatsApp", "Meta", "Messaging", "whatsapp.com whatsapp.net"),
    ("Raycast", "Raycast", "Productivity", "raycast.app raycast.com"),
]
catalog = {}
for name, company, category, domains in services:
    for domain in domains.split():
        if domain in catalog:
            raise ValueError(domain)
        catalog[domain] = dict(name=name, company=company, category=category)
path = Path(__file__).resolve().parents[1] / "Resources/Domains/services.json"
path.write_text(json.dumps(catalog, sort_keys=True, indent=2) + "\n")
