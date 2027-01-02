# Troubleshooting

| What you see | What to do |
| --- | --- |
| The installer finds no Kindle over USB | Close KOReader first (menu > ☰ > Exit), then plug in. Give the folder if needed: `--usb /Volumes/Kindle` |
| The installer can't connect over Wi-Fi | Wake the Kindle and open KOReader. Check that the SSH server is on and that both devices use the same Wi-Fi |
| No home page after installing | Restart KOReader. Plugins load only when it starts |
| "Connect Readwise" or "Readwise needs a new token" on the home page | Tap it and type the token from readwise.io/access_token. Making a new token in Readwise stops the old one. [Other ways](setup.md#the-readwise-token) |
| "Readwise could not be reached" | Check the Wi-Fi and try again. This is not about your token; the home page tells you if that is wrong |
| A book is missing from *Get new books* | Only EPUBs you uploaded can be downloaded. Books from the Readwise shop come without a file |
| A book doesn't sync | It has to come from *Get new books*. Copied by cable, it isn't linked |
| A phone highlight isn't on the Kindle | Highlights arrive when you open the book with Wi-Fi on. Close it and open it again |
| The phone opens at an old page | Look for its button to go to the newer place. See [your page](how-it-works.md#your-page) |
| A book has no shelf | Its entry wasn't found in Readwise Books, or two have the same title. It is looked up again once a day |
| A finished book didn't ask to be moved | Notes at the end of a book count as pages. Hold it on the Books page and choose *Finished* |
| A word has no dictionary | Magnifying glass tab > Settings > Dictionary settings > Download dictionaries |

Something else? Look at the last lines of `koreader/crash.log` on the Kindle, and [open an issue](../../../issues) with your Kindle model, firmware and KOReader version. Leave out your token, and check the log for book titles you'd rather not share.

**Never factory-reset or update the Kindle to fix something.** It can remove the jailbreak for good.
