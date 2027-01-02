# Setup

The short version is in the [README](../README.md#set-it-up-yourself). This page has the other ways and what comes after.

## Over Wi-Fi

Useful when you have no cable, or for updating without one.

1. On the Kindle, in KOReader: gear tab > Network > SSH server. Tick **Login without password** and start the server. It shows an address.
2. On your computer, on the same Wi-Fi:
   ```bash
   python3 scripts/install.py install --ip <kindle-ip>
   ```
   Don't know the address? `python3 scripts/install.py find` looks for it.
3. Add your token:
   ```bash
   python3 scripts/install.py token --ip <kindle-ip>
   ```
4. Untick **Login without password**. While it is on, anyone on your Wi-Fi can get into the Kindle. Your computer keeps working, because the installer left its key.
5. Restart KOReader: menu > ☰ > Exit > Restart KOReader.

Keep the Kindle awake with KOReader open while you do this. Asleep, it can't be reached.

## The Readwise token

Get it at [readwise.io/access_token](https://readwise.io/access_token). Any one of these will do:

- **On the Kindle.** Without a token, the home page has an *Add your token* button. Later you change it under *Settings* > *Readwise access token*. A token Readwise refuses is not saved.
- **As a file.** With the Kindle on a cable, save the token in a plain text file `readwise_token.txt` and put it in `koreader/settings` on the Kindle.
- **With the installer.** `python3 scripts/install.py token --usb`, or `--ip <kindle-ip>`.
- **Nothing at all**, if KOReader's own highlight exporter already has it.

If Readwise stops accepting the token, for instance after you made a new one, the home page says so and asks for the new one.

If you use that exporter, switch off its automatic export for these books. They already sync, and it would make second copies.

## What changes on the first start

- The home page opens with KOReader and after closing a book. *Settings* > *KOReader menu* is the way to everything else.
- Books open in a Kindle-like style. Tools menu > Home page > **Kindle look for books** switches it off and brings your own settings back.
- The sleep screen shows the cover of the current book, filling the screen. Change it in KOReader's own sleep screen settings.

## Update

```bash
git pull && python3 scripts/install.py install --usb
```

Restart KOReader afterwards. Your settings, links and waiting highlights stay.

## Uninstall

First switch off **Kindle look for books**, if you want your old style back. Then:

```bash
python3 scripts/install.py uninstall --usb
```

This removes the plugins and the token file. Books, highlights and reading positions stay on the Kindle and in Readwise.
