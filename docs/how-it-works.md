# How it works

Two plugins for [KOReader](https://github.com/koreader/koreader). `readwisesync` talks to Readwise; `home` shows the home page, your books and your articles. They run on the Kindle and call readwise.io directly.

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

A shelf is a book's status in Readwise Books. The Books page shows the last known shelves at once and then asks Readwise. A move on the Kindle shows right away and is sent when there is Wi-Fi. If the book was moved in Readwise later than on the Kindle, Readwise wins.

After you close a book, the Kindle may ask once: to move it to *Finished* if you got to the end, or to *Currently reading* if you read for three minutes. A finished book leaves the home page card until you open it again.

## Articles

The Articles page shows what is in Readwise Reader: Continue (started in the last six months), Shortlist, Later and Feed (the last 7 days). The inbox has a tab when there is something in it. PDFs and videos are left out, and EPUBs are on the Books page.

- **Getting them:** opening the page shows the last known list at once, then checks Readwise in a separate process, so the page stays usable. All of the shortlist, the started ones and the newest 50 in Later are kept for reading offline. Anything else is fetched when you tap it.
- **The file:** each article becomes a small EPUB in `koreader/readwise_articles`, with its pictures and a title page for the sleep screen. Fetching pictures contacts the sites they are on, as a browser would.
- **Highlights and your place** work as in books, except that a place counts as yours after 45 seconds, since articles are short.
- **At the end** you choose: archive and open the next, archive, or keep it where it is.
- **Hold an article** to archive it, save it for later or mark it as seen. Without Wi-Fi this waits. If the article was moved in Readwise later than on the Kindle, Readwise wins.
- **Clean-up:** the copy on the Kindle goes once the article has left your lists and its highlights are sent. Nothing is ever deleted in Readwise.

Not possible with Readwise's API: putting an article on the shortlist. Reading time of articles isn't recorded, as sessions are for books.

## The home page

On top is what you read last, a book or an article, and below it the other kind you are in the middle of. Time left in an article comes from Readwise. For a book it comes from your own speed in KOReader's reading statistics, once you have read five pages; until then you see a percentage. The time read today is from the same statistics, so it counts reading in KOReader on this Kindle only.

*Read next* takes unread articles from the Shortlist, then the newest in Later, and skips those of one minute.

*Worth remembering* shows one highlight from the books and articles on the Kindle and changes once a day. Each source has the same chance. Those that fit the page and weren't shown lately come first. *Open at page* shows it in the book. If you close the book there, it goes back to where you were reading; if you read on from there, that is your new place.

## The Readwise APIs used

| For | API |
| --- | --- |
| Articles, book files, page, new highlights | [Reader API](https://readwise.io/reader_api) |
| Highlights from elsewhere, deletions | [Readwise API](https://readwise.io/api_deets) |
| Shelves, reading sessions | [Books API](https://readwise.io/books_api), marked experimental |

## On the Kindle

| File in `koreader/settings` | What is in it |
| --- | --- |
| `readwise_token.txt` | Your token |
| `readwise_token_rejected` | A fingerprint of a token Readwise refused, never the token itself |
| `readwise_sync.lua` | Links, shelves, what was sent and what is waiting |
| `readwise_articles.lua` | The list of articles and the moves that are waiting |
| `readwise_text_*.txt` | The text of each linked book and article, to count positions in |

Covers are in `koreader/home_covers`.
