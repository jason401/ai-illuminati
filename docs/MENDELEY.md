# Mendeley tools

The built-in Mendeley connection (Settings → MCP → mendeley). The code is `app/modules/AIIntegrations/Mendeley*.swift` and
`PaperFetch.swift`; the chat side (attachments, the chat folder, approval cards) is `app/macos/MendeleyTools.swift`. The
promises each part keeps, and the tests that check them, are in `docs/MODULES.md` (the AIIntegrations rows).

The user's decision (2026-11-29): every personal-library feature the API offers is a tool; reads are always allowed;
every write asks (the PDF save too); a permanent delete asks too and its card has no Always allow. Groups, followers,
datasets and profile edits are left out. Folders are chosen only when the user names one.

## Adding a paper from a link or DOI (7/7)

What the user says: "이 논문 Mendeley에 추가해 줘 <link or DOI>". What the AI does:

1. `mendeley_reference_check(input)` decides which paper it is (a DOI, doi.org/arXiv/PubMed/PMC link, a publisher's page
   through its citation tags, or one reference line), whether the library has it, and, for a paper not in it or in it with
   no PDF, fetches a free PDF into the chat folder (`downloads/mendeley/<SHA-1 12>.pdf`) and reads it. Choices and unknown
   papers go back to the user (never picked or filled in by the AI).
2. The AI shows the preview as it is: the record, the library state, the PDF (source address, size, SHA-1) or "no free
   PDF: why", a preprint mark, and what would be written (item + PDF, item only, or the PDF only on the existing item).
3. When the user wants it, `mendeley_reference_add(save_id)`. If the user said "just add it" beforehand, the AI may call it
   at once: on Ask the card still asks the user; only Always allow writes without one.

Rules the check keeps:
- Free PDFs come from arXiv, Europe PMC, Crossref's PDF links, the landing page's `citation_pdf_url` and OpenAlex. For a
  published DOI, arXiv URLs are tried after the other sources. Candidates are tried until one is verified. A paywall,
  a login, a bot check or a 403 is never worked around.
- The publisher page's citation DOI takes precedence over a DOI in its URL path. A direct PDF can be identified by its DOI
  or looked up by its readable title, first author and year. An explicit arXiv version stays pinned for its PDF. The arXiv
  abstract page provides citation metadata for that version or when the indexes lack an arXiv entry.
- The app checks and pins public IP addresses before each HTTPS connection and each redirect. TLS verifies the source hostname.
- The fetched PDF is used when its own DOI (metadata or a labelled one on the first page) identifies the paper. When the PDF
  has no DOI, its normalized title and first author must match. Conflicting identifiers or titles, a scan, or insufficient
  evidence leaves the PDF out with an explanation. A verified preprint is marked in the preview with the published record.
  A preprint can print both the publication DOI and its own arXiv stamp. The two must agree with a known preprint link
  or with the arXiv URL and the paper's title and first author.
- With no PDF the preview says the user can download it and attach it to the chat (`mendeley_pdf_check` →
  `mendeley_save_pdf`).
- Already in the library with a PDF: nothing is written. No folder is chosen; `mendeley_folder_add` only when asked.
- Before each write, the add checks the SHA-1 again and requires a regular file and real directories under this chat's
  `downloads/mendeley`. A changed file requires a new check. A later save can attach a PDF to a previously saved record
  while the library list is still catching up. It rechecks the destination's bibliographic identity before attaching the
  PDF. Identical PDF bytes on a different item are reported as a conflict.
- A PDF attached to the chat uses `mendeley_pdf_check` → `mendeley_save_pdf` instead.
- No free PDF is fetched in a chat without its own folder, for a consulted AI or in Enterprise chats (no add there), or
  while `mendeley_save_pdf` or `mendeley_reference_add` is blocked.

## All tools and their default rules

Chats: "all" = every chat that uses Mendeley (Enterprise chats with the remote-data note); "member" = member chats outside
Enterprise (not a consulted AI, not a side chat). Rules change per tool in Settings → MCP → mendeley ⋯ → Tools….

| Tool | Part | Kind | Default | Card | Chats |
| --- | --- | --- | --- | --- | --- |
| `mendeley_search` | read | read | Allow | — | all |
| `mendeley_documents` | read | read | Allow | — | all |
| `mendeley_document` | read | read | Allow | — | all |
| `mendeley_folders` | read, 2/7 tree | read | Allow | — | all |
| `mendeley_annotations` | read | read | Allow | — | all |
| `mendeley_bibtex` | read | read | Allow | — | all |
| `mendeley_pdf_text` | read | read | Allow | — | all |
| `mendeley_pdf_search` | read | read | Allow | — | all |
| `mendeley_pdf_check` | PDF save 1–4/4 | read | Allow | — | member |
| `mendeley_save_pdf` | PDF save 1–4/4 | write | Ask | Always allow offered | member |
| `mendeley_folder_create` | 2/7 | write | Ask | Always allow offered | member |
| `mendeley_folder_update` | 2/7 | write | Ask | Always allow offered | member |
| `mendeley_folder_add` | 2/7 | write | Ask | Always allow offered | member |
| `mendeley_folder_remove` | 2/7 | write | Ask | Always allow offered | member |
| `mendeley_folder_delete` | 2/7 | irreversible | Ask | no Always allow | member |
| `mendeley_trash` | 3/7 | read | Allow | — | all |
| `mendeley_document_update` | 3/7 | write | Ask | Always allow offered | member |
| `mendeley_document_trash` | 3/7 | write | Ask | Always allow offered | member |
| `mendeley_trash_restore` | 3/7 | write | Ask | Always allow offered | member |
| `mendeley_document_delete` | 3/7 | irreversible | Ask | no Always allow | member |
| `mendeley_file_delete` | 3/7 | irreversible | Ask | no Always allow | member |
| `mendeley_note_add` | 4/7 | write | Ask | Always allow offered | member |
| `mendeley_highlight_add` | 4/7 | write | Ask | Always allow offered | member |
| `mendeley_annotation_update` | 4/7 | write | Ask | Always allow offered | member |
| `mendeley_annotation_delete` | 4/7 | irreversible | Ask | no Always allow | member |
| `mendeley_reference_check` | 5/7, 7/7 free PDF | read | Allow | — | member |
| `mendeley_reference_add` | 5/7, 7/7 free PDF | write | Ask | Always allow offered | member |

6/7 (`PaperFetch`) is no tool: the app fetches, never the AI. A write tool is unavailable while its check tool is blocked
(`mendeley_save_pdf` needs `mendeley_pdf_check`, `mendeley_reference_add` needs `mendeley_reference_check`). Every write is
checked again right before it is sent (the tool rule, the switch, Enterprise, the chat's access and the login it was
checked in); a refused card sends nothing.

## Checking it in a real account (the user's part)

- An arXiv link (`https://arxiv.org/abs/<id>`): the arXiv record, the PDF from arxiv.org, item + PDF.
- An open-access journal DOI (MDPI, Nature Communications): the Crossref record, the publisher's or Europe PMC's PDF.
- A paywalled DOI: the record only, "no free PDF: …" with the reason, and the note to attach the PDF by hand.
