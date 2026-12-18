# Nightly "Song of the day" task

A Claude scheduled task (daily, 22:43 local time) with the Notion, Withings, Google Calendar and Spotify connectors. Prompt, with personal details removed:

> Pick the Kanye West song from my Spotify playlist "Kanye West" that best fits TODAY, and one to start TOMORROW with, and write them to my Notion page "Song of the day" (<page id>).
>
> READ: the page's Check-in lines (Mood, Energy 1-10, What happened, Want: match or lift) and the json Data block with earlier picks; last night's sleep and today's steps from Withings; today's and tomorrow's calendar; my Morning Brief and Tasks pages; optionally what I played today on Spotify.
>
> SIGNALS FOR TODAY, by weight: the check-in, what happened, sleep and steps, what I played. Without a check-in, infer gently and score lower; never invent feelings. FOR TOMORROW: tomorrow's calendar, deadlines within 2 days, the alarm time.
>
> SCORING: 0-100 = mood and energy fit (0-40, or how well it lifts the mood) + fit with what happened (0-40) + sound and tempo for the moment (0-20). Consider at least 5 songs; don't repeat a pick from the last 7 days unless it wins by 15+.
>
> WRITE the page in this layout, then clear the Check-in lines for the next day (keep Want):

```
## Check-in
Mood:
Energy (1-10):
What happened:
Want (match or lift): match
## Today
**<title>** <score>/100
<one sentence why>
## Tomorrow
**<title>** <score>/100
<one sentence why>
## Data
(json code block)
{"generatedAt":"...","today":{"date":"YYYY-MM-DD","title":"...","url":"...","score":0,"why":"..."},"tomorrow":{...},"runnersUp":[...],"history":[...]}
```

> Never quote lyrics. Never write people's names onto the page.

The playlist themes used for matching (longing, struggle, celebration, faith, family and so on) are written out in the real prompt so the task can judge each song by what it is about, not by its title.
