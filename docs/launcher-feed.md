# The launcher feed (news and server status)

The launcher's news column and server notice come from one small JSON file that the project site serves. The URL is
part of each server profile (`FeedUrl`); the built-in profiles use `https://nexusascension.com/launcher/feed.json`.
The site does not serve it yet: until it does, the launcher shows its empty state ("No news: …").

The launcher fetches the feed when its window opens and every 10 minutes: one GET, 8 s timeout, at most 256 KiB, no
redirects, certificate checked. It must be https, except on this machine or a private LAN address (as for the
launcher API). Nothing is cached: offline means the empty state.

## Schema, version 1

```json
{
  "v": 1,
  "status": {
    "state": "online | degraded | maintenance | offline",
    "message": "optional, shown under the tagline (at most 140 characters)",
    "updated": "optional RFC 3339 time"
  },
  "news": [
    {
      "title": "required, at most 80 characters",
      "date": "optional, YYYY-MM-DD",
      "tag": "optional, at most 24 characters, shown upper-case",
      "summary": "optional, at most 240 characters (two lines show)",
      "url": "optional https link, opened in the browser on click",
      "image": "optional thumbnail bundled with the launcher: scene-01 .. scene-24"
    }
  ]
}
```

Rules the launcher applies (`LauncherFeedClient.Clean`):

- `v` must be 1; any other version is ignored as a whole, so a future schema can't half-render.
- At most 6 news items, newest first as given; items without a title are dropped.
- Longer text is cut with an ellipsis; control characters are removed.
- `state` other than the four values drops the status. A notice shows when `state` isn't `online` or a `message` is
  set; without a message the launcher says "The server is down for maintenance.", "… is offline." or "… is having
  problems.".
- `url` must pass the same https rule; otherwise the card isn't clickable.
- `image` names a bundled thumbnail only; anything else (a URL included) is ignored and a bundled one is picked by
  position. The launcher never downloads images.

`launcher-feed.example.json` shows the shape with placeholder text; it is not real news.
