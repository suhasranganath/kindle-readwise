# Guide for AI assistants

This repo turns a jailbroken Kindle into a Readwise device, with two KOReader plugins: articles from Readwise Reader, books from Readwise Books, and the highlights in both, synced both ways. Two kinds of work happen here:

- **Someone wants their Kindle set up:** follow [Set up a Kindle](#set-up-a-kindle). Don't change the repo.
- **Someone wants to change the code:** go to [Change the code](#change-the-code).

## Rules

1. **Never handle the Readwise token.** Don't ask for it in chat, don't read it, don't print it. The person runs the `token` command in their own terminal. It is stored on the Kindle in `koreader/settings/readwise_token.txt`, or in `koreader/settings.reader.lua` if they used KOReader's own exporter; don't print either file.
2. **Don't invent a jailbreak.** Methods depend on the exact model and firmware and change often. Use only what kindlemodding.org says today for that Kindle. If it lists none, say so and stop.
3. **Never factory-reset or update the Kindle**, and never suggest it as a fix. Either can remove the jailbreak for good.
4. **Say the risk before the jailbreak** and get a clear yes: it isn't supported by Amazon, it can go wrong, and it may affect the warranty.
5. **Don't delete books or anything else on the Kindle** unless the person asks for that.
6. **Report what you checked.** If a step could not be verified, say so.

## Set up a Kindle

Ask one thing at a time, in plain words. People doing this may never have used a terminal.

### 1. What they have

Ask for the Kindle model and firmware (Settings > Device options > Device info) and whether it is jailbroken. Tell them to keep it in Airplane Mode until the jailbreak, so it can't update itself. They don't need to send the full serial number; the jailbreak finder uses only its first 8 characters.

They also need a Readwise account with at least one EPUB uploaded in Readwise Books or Reader.

Already jailbroken, with KOReader? Go to step 4.

### 2. Jailbreak

Read https://kindlemodding.org/jailbreaking/ and use https://kindlemodding.org/jailbreak-wizard.html to find the method for that model and firmware. Read that method's whole page before giving the first step. The person does it on the Kindle; you guide them.

### 3. KOReader

In the Kindle's home screen search bar, with Wi-Fi on: `;kpm update`, then `;kpm install koreader`. A KOReader item appears in the library; tapping it starts KOReader. Source: https://kindlemodding.org/jailbreaking/whats-next/getting-koreader/

If kpm fails, use the manual copy in https://github.com/koreader/koreader/wiki/Installation-on-Kindle-devices. KOReader has to end up in `/mnt/us/koreader`.

### 4. Install the plugins

From the repo folder. The script needs Python 3 and nothing else, and prints JSON with `ok`, and `problem` and `fix` when something is wrong.

**By cable** (simplest). KOReader must be closed: KOReader menu > ☰ > Exit. Then connect the Kindle.

```bash
python3 scripts/install.py install --usb
```

**Over Wi-Fi.** The person opens KOReader > gear tab > Network > SSH server, ticks *Login without password*, starts the server, and reads you the address. The Kindle must be awake.

```bash
python3 scripts/install.py install --ip <kindle-ip>
```

The first connection adds a key made for this (`~/.ssh/kindle_readwise`). Afterwards, have them untick *Login without password*: until then, anyone on that Wi-Fi can get in.

### 5. The token

The person runs this themselves, in their own terminal window, with a token from https://readwise.io/access_token. Nothing shows while they paste. It refuses to run without a real terminal, so don't try to run it for them.

```bash
python3 scripts/install.py token --usb
```

Or on the Kindle: the home page asks for it when there is none, and *Settings* > *Readwise access token* changes it. Typing it there is slower but needs no computer.

### 6. Check

1. `python3 scripts/install.py status --usb` (or `--ip`): both plugins `up to date`, `token_file` true (false is fine if KOReader's exporter already had the token).
2. They eject the cable and restart KOReader. The home page comes up by itself.
3. *Settings* > *Get new books* lists their EPUBs. They download one.
4. *Books* shows it on its shelf.
5. They open it, highlight a sentence and close it. Within a minute it is in Readwise.

Then tell them the daily routine: upload to Readwise, tap *Get new books*, read. Mention that the first run changes two looks, both reversible: books open in a Kindle-like style (tools menu > Home page > Kindle look for books), and the sleep screen shows the current cover (KOReader's own sleep screen settings).

For anything that goes wrong, see [docs/troubleshooting.md](docs/troubleshooting.md).

If they want the dashboard too, see [docs/dashboard.md](docs/dashboard.md) after all of this works.

## Change the code

| Path | What it does |
| --- | --- |
| `plugins/home.koplugin/main.lua` | Home page plugin: collects what to show, handles taps, sleep screen, covers |
| `plugins/home.koplugin/homepage.lua` | Draws the page. All positions are for 1236x1648 and scaled to the screen |
| `plugins/home.koplugin/front.lua` | The first page, the highlight page, *Settings*, the card that asks for a token, and the tabs at the bottom |
| `plugins/home.koplugin/reading.lua` | Time read today, time left in a book, the highlight of the day |
| `plugins/home.koplugin/library.lua` | The shelf tabs and cover grid |
| `plugins/home.koplugin/articles.lua` | The articles page |
| `plugins/home.koplugin/kindlelook.lua` | The Kindle-like style, with a backup of the settings it replaces |
| `plugins/readwisesync.koplugin/main.lua` | When to sync: opening, closing, waking; downloads; menus |
| `plugins/readwisesync.koplugin/core.lua` | Talks to Readwise; finds a passage or position in a book. No screens |
| `plugins/readwisesync.koplugin/sessions.lua` | Turns page turns into reading sessions |
| `plugins/readwisesync.koplugin/shelves.lua` | Shelves: cache, waiting moves, conflicts |
| `plugins/readwisesync.koplugin/articles.lua` | Reader articles: lists, waiting moves, what to download. No screens |
| `plugins/readwisesync.koplugin/articlefile.lua` | Makes the EPUB of an article |
| `plugins/readwisesync.koplugin/articlesync.lua` | Opening, finishing, moving and refreshing articles |
| `scripts/install.py` | Install, token, status, uninstall |
| `tests/shelves_test.lua` | Shelf rules against a pretend Readwise |
| `tests/token_test.lua` | Missing, refused and working tokens |
| `tests/reading_test.lua` | Times and the highlight of the day |
| `tests/articles_test.lua` | Article rules against a pretend Readwise |

Behaviour and the reasons behind it are in [docs/how-it-works.md](docs/how-it-works.md). Keep these promises when you change anything:

- **Only linked books are touched.** Links are made by *Get new books*.
- **A highlight is deleted on one side only after it was seen being deleted on the other.** A missing list or lost settings must never look like a deletion.
- **Nothing is lost offline.** Write to the settings file first, send afterwards, remove once Readwise has answered.
- **Readwise records a session again if it is sent again.** One that may have arrived is looked up before it is resent.
- **Keep to the rate limits:** 20 requests a minute for most lists.
- **Network calls stop the screen.** Keep them few and short, and show cached data first.

Plugins are Lua 5.1 (LuaJIT) and load when KOReader starts, so every change needs a restart. A Kindle with SSH on can check syntax and run the test with KOReader's own LuaJIT:

```bash
scp -P 2222 -r plugins tests root@<kindle-ip>:/tmp/kr/
ssh -p 2222 root@<kindle-ip> 'cd /mnt/us/koreader && ./luajit /tmp/kr/tests/shelves_test.lua /tmp/kr/plugins'
ssh -p 2222 root@<kindle-ip> 'cd /mnt/us/koreader && ./luajit /tmp/kr/tests/articles_test.lua /tmp/kr/plugins'
```

Errors at run time are in `/mnt/us/koreader/crash.log`. Lines from this project start with `Readwise sync:` or `Home page:`.

Never commit tokens, addresses, serial numbers or anyone's reading data. Screenshots use sample books.
