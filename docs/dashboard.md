# Add a dashboard

[kindle-trmnl](https://github.com/kairothq/kindle-trmnl) turns a Kindle into an e-ink dashboard: tasks, calendar, habits, weather and more. It is a separate project, and the two work side by side.

Unlike the reader, the dashboard needs a computer on your Wi-Fi that stays on, because that is what draws the screens.

1. Set up this project first and check that it works.
2. Install kindle-trmnl with its own instructions. The home page then has a *Dashboard* tab.
3. On its own, kindle-trmnl starts the dashboard whenever KOReader opens, and keeps the Kindle awake. To read as well, change that with the patch here. In your kindle-trmnl folder:
   ```bash
   git apply /path/to/kindle-readwise/docs/dashboard/trmnl-with-home-page.patch
   ```
   Then run its `scripts/setup_kindle.py install` again and restart KOReader.

With the patch, the dashboard starts only when you tap it, the Kindle may sleep while you read, and closing the dashboard brings you back to the home page.

The patch was made for kindle-trmnl at commit `e9cba26`. If it no longer applies, ask an AI assistant to make the same changes; each is marked `Home page:` in the patch.

## The screens in the README

They are a customised version, drawn upright instead of sideways: tasks come from Todoist, goals from a note, and the daily highlight from Readwise. That code isn't in this repo. kindle-trmnl is made to be changed this way, so you can ask an AI assistant for what you want, for example:

> Make my kindle-trmnl dashboard upright, take the tasks from Todoist, and add a screen with one of my Readwise highlights each day.
