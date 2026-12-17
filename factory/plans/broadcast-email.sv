<sv-page label="plan: broadcast email" category="plans">

<sv-prose id="b1">
# Plan: broadcast email — consent, mailings, a block editor

*Drafted by the controller, 2026-12-17. Rounds 1 and 2 answered by the human the same day (in chat, not on this page). **Confirmed: ready for building, C1 first.***

## Design tree

**Settled (brief, ADRs, what is built)**

- **The brief's third pillar:** newsletters and appeals to segments chosen by dropdown field. No automation builder.
- **Transport (ADR 0021):** AWS SES London. Marketing is isolated from transactional mail: its own subdomain `mail.keep-together.org.uk`, its own configuration set, SES Tenants per group for reputation. From `Group name <slug@mail.…>`, Reply-To the group's own address. Transactional stays on `keep-mail-tx` / `auth.` and is untouched by this plan.
- **Suppression is centralised in comms (rule 5):** a hard bounce suppresses the address (built: `comms::suppressions`). Marketing also needs consent; transactional never consults it.
- **Consent is an immutable per-channel, per-purpose log; preferences are derived (rule 2).** Not built yet (`docs/architecture.md`: `consent`, "not built yet"). Model per research B5.4 (GDPRX): who, when, how, exactly what for (the wording shown), which channel.
- **Erasure anonymises (rule 3):** an anonymised contact has no address, so can't be mailed; their consent log stays.

**Confirmed in round 1** (2026-12-17)

- **Who may be mailed: recorded consent only.** A contact is mailable for a purpose only with a current "yes" in the consent log. Sources: the donor (donation page, public sign-up form) or staff recording how it was given (paper form, in person, by email, by phone) with a note. No soft opt-in, no bare "may email" switch.
- **Editor: a block editor.** Drag-and-drop sections, columns, buttons.
- **Tracking: delivery only.** Sent, delivered, bounced, complained, unsubscribed. No open pixel, no rewritten links.
- **Lists: group-defined purposes.** Every group starts with "News and appeals" and can add more ("Events", "Volunteering"). Consent and unsubscribe are per purpose.

**Confirmed in round 2** (2026-12-17; the controller's proposals, as suggested except the cap)

- **The email is our own JSON block document, rendered on the server.** Blocks: heading, text (bold, italic, links, lists), image, button, divider, spacer, two columns (each holding the same blocks), and a "Donate" button that links to the group's `/give` page. Rendered in Rust: blocks → MJML → HTML with `mrml` (MIT, a Rust MJML), plus a plain-text copy derived from the same blocks. The editor is ours (React, dnd-kit), so stored documents, preview and sent mail all come from one renderer. Off-the-shelf editors were looked at (easy-email: upkeep unclear; Templatical: not MIT; Unlayer, email-builder-js: browser-side HTML we'd have to trust and re-render).
- **The footer isn't editable:** the group's name and postal address (PECR: the sender must be identifiable), why the reader gets it ("you agreed to News and appeals on 3 May 2026"), and the unsubscribe link.
- **Unsubscribe:** RFC 8058 one-click (`List-Unsubscribe` + `List-Unsubscribe-Post`) and a link to a public preferences page (`/prefs/<token>`, signed, no sign-in) listing the group's purposes with on/off. Both write consent withdrawals (source `unsubscribe`). A spam complaint on a mailing withdraws consent for that mailing's purpose (source `complaint`).
- **Public sign-up form** `/join/<group>`: name, email, purposes ticked (unticked by default). **Double opt-in:** consent is recorded only when the person clicks the confirmation email, so nobody can sign up someone else.
- **Donation page:** one unticked box per public purpose under the Gift Aid section; recorded with the gift, the wording version shown, in the same transaction.
- **Audience:** one purpose (required), optionally narrowed by dropdown-field values (any of / none of). Always excluded, and counted on screen: no consent, suppressed, no email, deceased, archived, anonymised, on hold. Recipients are snapshotted when the mailing is sent.
- **Sending:** a job, one org at a time, throttled to the SES rate; one row per recipient with its status. Test send to yourself before the real send. No scheduling in v1.
- **Guards:** a per-group daily cap of 500 (human, round 2), and an automatic pause of a group's marketing when its bounce rate passes 5% or complaints pass 0.1% over the last 1,000 sends (SES Tenants does the account-side half). Staff see why it paused.
</sv-prose>

<sv-prose id="b2">
## Brief

### Goal

A group can record who agreed to which kind of email and how, collect that agreement on its donation page and a public sign-up form, write a newsletter or appeal in a block editor, send it to everyone who agreed to that purpose (optionally narrowed by dropdown fields), and see what was delivered, bounced and unsubscribed. Every unsubscribe and complaint flows back into the consent log.

**Out of scope:** open and click tracking; scheduling; automations and journeys; A/B tests; a group's own sending domain (ADR 0021: later); SMS (the log is per channel so it fits later); importing consent from CSV (with CSV import, later).

### Domain rules that apply

- **2 (consent log):** the core of step C1. Append-only; preferences derived; every row has source, method, wording.
- **3 (anonymise):** anonymised contacts drop out of audiences; their log rows stay (dated, no personal data beyond the contact id).
- **5 (suppression in comms):** marketing sends ask `comms` for both suppression and consent; transactional sends are unchanged.
- **6 (tenancy):** purposes, wording, mailings, recipients are org-file tables. The SES event webhook is platform-level and routes by the tenant tag on the message, as Stripe/GoCardless webhooks route by account.

### Contracts and tables (org file)

- `consent_purposes` — `comms.purpose` contract (name, description, public?, archived), counter `purpose_version`. Seeded "News and appeals".
- `consent_wordings` — the exact text shown, deduplicated by hash (B5.4). Written inside the consent command; no contract of its own.
- `consent_events` — append-only: contact, channel (`email`), purpose, `granted`/`withdrawn`, at, source (`donation_page`, `signup_form`, `staff`, `unsubscribe`, `complaint`), method (staff: `paper`, `in_person`, `email`, `phone`), wording, note, recorded_by. A command (`comms.consent.record`), not an edit contract: rows are never updated. Revisions don't apply (it's a log); the contact history shows each row.
- `consent_current` — derived (contact, channel, purpose) → state, written by the command's projection hook in the same transaction, for audience queries.
- `mailings` — `comms.mailing` contract: subject, preheader, purpose, audience filter, blocks (JSON, versioned), status (`draft`/`sending`/`sent`/`paused`), counter `mailing_version`.
- `mailing_recipients` — snapshot at send: contact, address, status (`queued`/`sent`/`delivered`/`bounced`/`complained`/`unsubscribed`/`skipped`), provider message id. Written by the send job and by event ingestion (system-owned).
- `mail_events` — raw SES events stored once by id (as `stripe_events`), for replay and audit.
- `mailing_images` — uploaded images in the org's files store, served publicly at an unguessable URL.

Schema: new tables only, so no loosen/backfill/tighten split except the seeded purpose (a step backfills it into existing org files).

### Steps

1. **C1 consent log** (comms crate + api routes). Purposes contract, wordings, events command, current projection, reads ("mailable for purpose P"). Contact page: a Consent section (current state per purpose, the log, "record consent" with method + note). Settings → Email: purposes. *No mail yet.*
2. **C2 capture on the donation page** ∥ C3. Unticked box per public purpose; recorded with the gift.
3. **C3 public sign-up form with double opt-in** ∥ C2. `/join/<group>`, confirmation email (transactional), consent on click.
4. **C4 SES marketing transport and events** ∥ C1–C3. SES v2 `SendEmail` with the configuration set and tenant tag, List-Unsubscribe headers; platform webhook for SES events (EventBridge API destination, API-key header) → `mail_events` → bounce suppresses, complaint withdraws consent. Fake transport for cargo tests and QC (`KEEP_MARKETING_MAIL=off|fake|ses`). **Human:** `scripts/aws/ses-marketing.sh` (the `mail.` identity, configuration set, event destination, production access).
5. **C5 unsubscribe and preferences page.** Signed tokens, one-click POST, `/prefs/<token>`.
6. **C6 block document and renderer.** JSON schema (versioned, upcasters as ADR 0013), mrml rendering, plain text, the fixed footer, image upload + public serving. Golden-file tests of rendered HTML.
7. **C7 the editor.** Mailings list, the block editor (dnd-kit), live preview in a sandboxed iframe from the server renderer (desktop / phone widths), test send.
8. **C8 audience and send.** Purpose + dropdown filters with live counts and the exclusion breakdown; send confirmation; the send job; per-recipient rows; daily cap and auto-pause.
9. **C9 report and history.** Per-mailing counts and recipient list; contact history shows mailings received.
10. **C10 QC flows, docs, ADRs.** QC flows for every new page; ADR "consent log" and ADR "mailing documents"; ADR 0021 amendment (marketing transport as built); ops (SES marketing setup, the webhook).

### Tests

- Consent: a withdrawal after a grant makes the contact unmailable; a grant after a withdrawal makes them mailable again; "as at date X" answers from the log; complaint and unsubscribe write withdrawals with their source; transactional mail ignores all of it.
- Audience: every exclusion (no consent, suppressed, deceased, archived, anonymised, no email) is a named test; dropdown filters narrow correctly; the snapshot doesn't change after send.
- Double opt-in: no consent until the click; an expired or reused token does nothing.
- Renderer: golden HTML per block type; the footer is always present; plain text matches.
- Events: a bounce suppresses; a complaint withdraws for the mailing's purpose only; a duplicate event is stored once; an event for an unknown tenant is stored and not run.
- Isolation (every route): org B never sees A's purposes, mailings, recipients, images; A's ids under B's slug are 404; a preferences token for A's contact can't touch B.
- Guards: the cap stops the job; the auto-pause trips at the thresholds and says why.
</sv-prose>

<sv-prose id="b3">
## Round 2 (answered 2026-12-17)

1. Own block document rendered with mrml in Rust, editor built by us: **yes**.
2. Double opt-in on the public sign-up form: **yes**.
3. Guards: **daily cap 500 per group**; auto-pause at 5% bounces / 0.1% complaints over the last 1,000 sends: **yes**.
4. Order: **C1 consent log first**, then C2/C3 capture ∥ C4 transport ∥ C6 renderer, then C7 editor, C8 send, C9 report, C10.
</sv-prose>

</sv-page>
