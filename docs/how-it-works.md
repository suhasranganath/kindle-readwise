# How it works

Two plugins for [KOReader](https://github.com/koreader/koreader). `readwisesync` talks to Readwise; `home` shows the home page and the library. They run on the Kindle and call readwise.io directly.

```mermaid
sequenceDiagram
    participant You
    participant Kindle
    participant Readwise
    You->>Readwise: Upload an EPUB
    You->>Kindle: Tap "Get new books"
    Kindle->>Readwise: Which EPUBs are not here yet?
    Readwise-->>Kindle: The book file
    Note over Kindle: The book is now linked
    You->>Kindle: Open the book
    Readwise-->>Kindle: New highlights, deletions, latest page
    You->>Kindle: Read, highlight, close
    Kindle->>Readwise: Highlights, page, reading session
    Kindle->>You: Finished? Move it to that shelf?
```

## Books

*Get new books* lists the EPUBs you uploaded that aren't on the Kindle and saves them in `documents/Books`. That is also what links a file to its entry in Readwise. Files you copy by cable can be read, but they don't sync.

It is a tap rather than automatic, so the Kindle never fills up by itself.

## Highlights

- **From the Kindle:** sent when you close the book, or the next time there is Wi-Fi.
- **To the Kindle:** fetched when you open the book. Each passage is looked up by its text, so it lands on the exact words. One that can't be found is counted in the message, never guessed.
- **Deleted:** a highlight is removed on the other side only if it was seen being deleted. If the Kindle's data were lost, nothing would be deleted in Readwise. The last 50 removed on the Kindle are kept in its settings file.

## Your page

The place is counted in the book's text, so it is the same on any screen size. If Readwise is somewhere else when you open the book, the Kindle asks before going there.

Jumping ahead doesn't count as reading. A new place becomes yours after about three minutes of reading there, whether it is further on or further back.

Readwise keeps two positions: reading progress, which its API can change, and the last place open in each app, which it can't. So the phone may open at its own last place and offer to go to the newer one.

## Reading sessions

Page turns become sessions. More than two minutes on one page counts as time away, a 15-minute break starts a new session, and less than a minute isn't recorded. To switch it off: tools menu > Readwise book sync > Send reading sessions.

## Shelves

A shelf is a book's status in Readwise Books. The library shows the last known shelves at once and then asks Readwise. A move on the Kindle shows right away and is sent when there is Wi-Fi. If the book was moved in Readwise later than on the Kindle, Readwise wins.

After you close a book, the Kindle may ask once: to move it to *Finished* if you got to the end, or to *Currently reading* if you read for three minutes. A finished book leaves the home page card until you open it again.

## The Readwise APIs used

| For | API |
| --- | --- |
| Book files, page, new highlights | [Reader API](https://readwise.io/reader_api) |
| Highlights from elsewhere, deletions | [Readwise API](https://readwise.io/api_deets) |
| Shelves, reading sessions | [Books API](https://readwise.io/books_api), marked experimental |

## On the Kindle

| File in `koreader/settings` | What is in it |
| --- | --- |
| `readwise_token.txt` | Your token |
| `readwise_sync.lua` | Links, shelves, what was sent and what is waiting |
| `readwise_text_*.txt` | The text of each linked book, to count positions in |

Covers are in `koreader/home_covers`.
