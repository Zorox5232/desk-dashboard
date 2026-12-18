# Desk Dashboard

A quiet, dark Windows dashboard that slides down from the top edge of the screen when you rest the mouse there. It shows deadlines, calendar and work shifts, a daily brief, sleep and steps from a Withings watch, and a **Song of the day** picked every night from a Kanye West playlist to fit how the day went.

Built with Claude. Plain HTML + PowerShell, no build step, no npm.

## What's in it
| File | What |
|------|------|
| `dashboard.html` | The page: layout, styling, all calculations |
| `popup.ps1` | Hidden Chrome app window, hover detection on the top edge, slide animation |
| `dashboard-helper.ps1` | Reads Notion every 10 min, Done buttons, mood check-in, a thin amber line on the screen edge while something is due within 48 h |
| `withings-sync.ps1` | Local Withings connector using your own free developer app |
| `start-dashboard.vbs`, `stop-dashboard.ps1`, `restart-dashboard.bat` | Start, stop, restart |
| `fonts/` | IBM Plex, stored locally (SIL Open Font License) |
| `example-data/` | Sample data files to try the page without any accounts |
| `song-picker/pick.py` | The song-picking algorithm (affect, theme and tempo scoring) |
| `song-task-prompt.md` | The nightly scheduled task that gathers the inputs and runs the picker |

## Try it in 10 seconds
Copy the files from `example-data/` next to `dashboard.html` and open `dashboard.html` in Chrome.

## Full setup (Windows)
1. **Notion.** Create pages "Tasks", "Morning Brief" and "Song of the day" (see the song page layout in `song-task-prompt.md`). Make an internal integration at notion.so/profile/integrations and connect it to those pages (... > Connections).
2. Copy `dashboard-helper.example.json` to `dashboard-helper.json` and fill in the page ids.
3. Run once in your own terminal and paste the integration secret (right-click to paste):
   `powershell -ExecutionPolicy Bypass -File dashboard-helper.ps1 -Setup`
   The secret is stored encrypted with Windows DPAPI in `notion-auth.xml`, readable only by your Windows account.
4. **Withings (optional).** Create an app at developer.withings.com with callback `http://localhost:8765/callback`, then run `withings-sync.ps1 -Setup`.
5. Double-click `start-dashboard.vbs`. For autostart, put a shortcut to it in `shell:startup`.

`data.js` (calendar, tasks, brief) is written by a scheduled Claude task in the author's setup; the page works without it but shows less.

## Song of the day
- Every night a cloud scheduled task (see `song-task-prompt.md`) reads your check-in, sleep, steps, calendar and tasks, scores songs from the playlist 0 to 100 and writes today's and tomorrow's pick to the Notion page.
- Check in on the dashboard (mood in one word, energy 1 to 10, what happened, match the mood or lift it) or straight on the Notion page from your phone.
- The helper copies the page into `song.js` and `mood.js`, which the page reads.

## Privacy
Everything personal stays out of git (see `.gitignore`): tokens, logs, your data files and the Chrome profile. The helper only listens on 127.0.0.1 with a key that changes on every start.

## License
MIT. Song titles belong to their owners; no lyrics are included or quoted.
