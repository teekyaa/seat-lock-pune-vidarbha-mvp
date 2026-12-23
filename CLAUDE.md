# Seat Lock (working title)

Mobile-first web app for cost-sharing carpools between Pune and Vidarbha (Nagpur, Wardha, Chandrapur). It cuts last-minute cancellations by locking every seat with a UPI advance under a time-based refund policy. Built to work alongside the community WhatsApp groups, not replace them.

Full PRD: `docs/PRD.md` (exported from the Claude Doc; not in the repo yet). `PRD_REVIEW.md` records how the prototype maps to each PRD story, contradictions in the PRD, and decisions still open. If the code and the PRD disagree, the code is the source of truth for what exists; the PRD is the source of truth for what we intend. Flag mismatches instead of silently "fixing" either.

## Current status

The production stack is built (`api/` Django + DRF + Celery, `web/` Next.js). The old Node/SQLite demo lives in `prototype/` for reference only. Build plan and the decisions taken to unblock it: `docs/PRODUCTION_PLAN.md`.

- Built so far:
  - Phone OTP sign-in (hashed codes, 5 min expiry, 5 tries), bearer tokens kept in an httpOnly cookie by the web app, profiles, saved cars, UPI ID.
  - OTP delivery: WhatsApp Cloud API authentication template first, Message Central VerifyNow SMS as fallback (it generates and checks its own code), TextBee for development; "Send by SMS instead" on the login screen. Abuse limits: escalating resend wait (60 s, 2 min, 5 min), 15 minute and daily caps per number *from one network* and per IP, a distinct-numbers-per-IP cap, an hourly cap per number across networks (delays only), a global hourly spend cap, and `OTPAbuseFlag` rows that block a number from one network (24 h, doubling) or an IP (1 h) after 5 limit hits, reviewed in Django admin. Never auto-block a number everywhere: anyone can type it, so that locks its owner out. Verifying a code needs the `request_id` returned to the browser that asked.
  - Route network (Phase 1 of `docs/ROUTE_NETWORK_SPEC.md`): places, verified legs and named via-routes in `api/apps/routes`; posting picks From/To, a via route and its stops, an exact pickup point (Mappls search, plain-text fallback), and is priced per leg with the 15% cap. Rides store the stops, distance and tolls they were priced on. Legacy `city_pairs` rides still work. Search matches a ride's own start and end only; stops along the way come in Phase 2.
  - Optional advance: a percentage of the fare with no floor or ceiling, and drivers can switch it off. No-advance seats confirm when the driver accepts and never create payment or refund records.
  - Server-rendered ride pages with per-ride OG images and WhatsApp share.
  - Full booking flow with row locking, UPI deep link, cancellation tiers, refill refunds, driver cancel with season strikes, reschedule rule, waitlist offers, reconfirmation, trip confirmation, no-show and dispute, refund received and overdue disputes, report and block, women-only (staff-verified), append-only reliability events with a materialised public record.
  - Notification rows + per-minute tick (`manage.py run_scheduler`, one process guarded by a PostgreSQL advisory lock) delivering in-app, email and Web Push. The Celery task still exists but is not deployed.
  - Domain events (`docs/EVENTS_KAFKA.md`): booking, ride, reliability and OTP-block changes write a transactional outbox row in the same DB transaction (save hooks in `apps/events/signals.py`); `run_outbox_relay` publishes to Kafka (idempotent producer, at-least-once, backoff); `run_event_consumer --consumer metrics` builds `DailyMetric` idempotently via `ProcessedEvent`. Off unless `KAFKA_ENABLED=1`. Events carry no contact details.
  - Deployment (Option A, `deploy/`): Docker Compose for one Oracle Always Free VM (Caddy behind Cloudflare, web, api, scheduler, relay, consumer, PostgreSQL 16, Redis, single-node KRaft Kafka), nightly encrypted `pg_dump` to R2. Started and checked in CI, not yet deployed.
  - Passenger-only emergency trip links with hashed tokens, explicit revoke/replace, and expiry 24 hours after expected arrival.
  - Member vouching with a five-active-vouches-given limit, withdrawal, and late-cancellation attribution on voucher profiles.
  - Seat-wanted requests with route/date flexibility and deduplicated in-app/email/Web Push match alerts through the notification dispatcher.
  - Co-driver preference on ride posting, passenger/co-driver request and waitlist roles, licence self-attestation, booking labels, and a separate late-cancellation record. Co-driver verification and fare/legal rules remain open.
  - Django admin ops console: no-show rulings, reports, reliability corrections, women-only verification, policy versions, city pairs, seasons, audit log.
  - 273 pytest tests in `api/tests`; PostgreSQL-only tests (last-seat race, scheduler lock, TOTP replay) and the real-Kafka round trip run in CI.
- In progress: nothing.
- Known issues / not done:
  - CI runs the tests on PostgreSQL, Redis and Kafka, and starts the whole Docker stack on arm64 (`deploy/smoke-test.sh`). No load test has been run.
  - WhatsApp and VerifyNow senders are built and tested against mocked APIs only. They need a Meta Business account, an approved template and a VerifyNow account before real use. WhatsApp delivery failures arrive by webhook, which is not built, so a number not on WhatsApp relies on the user tapping "Send by SMS instead".
  - City pair distances, tolls and fuel cost are placeholders (`seed_reference_data`).
  - Photos are a URL field; no object storage. The ID verification provider is not built. Emergency trip links need a public deployment before they can be shared across devices. Vouches are social context only and do not verify identity or safety.
  - Co-driver licence claims are self-attested, not verified. Same fare and cancellation treatment is a prototype default; decide public licensing checks, duties, insurance and any discount before launch.

## Scope

In the MVP: phone OTP signup and profiles, ride posting with fair fare suggestion and optional co-driver preference, WhatsApp share cards, ride search, passenger/co-driver seat requests and waitlist, acceptance, UPI advance via deep link, cancellation tiers, reconfirmation messages, waitlist with automatic refill offers, reliability record, post-trip confirmation, women-only rides, report and block. Co-driver verification and public fare/legal decisions remain open.

Not in the MVP (do not build unless asked):
- Train ticket resale or transfer of any kind
- Escrow, in-app payments, payment gateways, commissions
- In-app chat, live GPS tracking, native apps
- Other corridors, commute pooling, smart matching, dynamic pricing

## Hard rules

1. **The app never holds money.** It generates UPI deep links (`upi://pay?pa=…&pn=…&am=…&cu=INR&tn=<booking code>`) and records claims ("I've paid", "Advance received", "Refund received"). No gateway integration.
2. **Fares stay cost-sharing.** Suggested fare = (distance_km × fuel_cost_per_km + tolls) ÷ (seats offered + 1), summed over the route legs the trip covers. Driver may go at most 15% above it. Distance and tolls come from verified route legs (measured once, checked by a person; `source=demo` legs are refused outside DEBUG), never from a maps API at request time.
3. **Contact details are private until confirmation.** Phone numbers, UPI IDs and car registration are visible only to confirmed co-travellers on the same ride.
4. **Never store ID numbers.** ID verification stores only result, provider and date.
5. **Every booking stores its `policy_version_id`.** Policy changes never apply retroactively.
6. **Time:** store UTC, display IST with weekday. Show users exact cutoff timestamps, never "48 hours before".
7. **Money amounts are integer rupees.**
8. **Dev data stays synthetic.** Never commit databases or `.env` files. `seed_demo` and `OTP_DEBUG_ECHO` are development only.

## Cancellation and advance policy

Values live in `policy_versions` (current defaults shown).

- Advance = 30% of seat fare, rounded to nearest ₹50 (at least one ₹50 step, never above the fare), no floor or ceiling since policy 2026-11-v2. Paid passenger to driver directly. Drivers may switch the advance off per ride; those seats confirm on acceptance and the refund tiers don't apply, but cancellations still create reliability events.
- Seat confirms only when the driver taps "Advance received". Unpaid holds expire after 2 hours.

Passenger cancels:
| Timing before departure | Advance |
| --- | --- |
| More than 48 h | Full refund, due within 24 h |
| 48 h to 12 h | Driver keeps half |
| Under 12 h or no-show | Driver keeps all |
| Seat refilled before departure | Full refund, any timing |

Penalty-tier outcomes are decided at departure or on refill, whichever is first (`refund_outcome = 'pending_refill'` until then).

Driver cancels: full refund to all passengers, due within 24 h. Under 48 h it is a late cancellation on their public record; a second late cancellation in one festival season blocks posting for the rest of that season. Moving departure by more than 2 h after confirmation lets passengers cancel free and counts as a driver change.

No-show: driver can mark it from departure + 30 min; passenger has 24 h to dispute. A refund unconfirmed 24 h after its due date shows as an open dispute on the driver's profile.

## Booking status flow

`requested → accepted → advance_claimed → confirmed → completed`

Exits: `declined` / `expired` (from requested), hold expiry (from accepted, after 2 h unpaid), `cancelled_passenger`, `cancelled_driver`, `no_show` (from confirmed). Only confirmed bookings count against seats or create reliability events.

## Data model (summary)

`users`, `vehicles`, `city_pairs` (legacy), `places`, `legs`, `routes` + `route_stops`, `policy_versions`, `seasons`, `rides` (route, From/To places, priced stop snapshot, exact pickup, `advance_required`, co-driver preference), `bookings` (passenger/co-driver role and licence self-attestation timestamp), `payments` (records only), `waitlist_entries` (role preserved), `trip_confirmations`, `reliability_events` (append-only; corrections are new events), `vouches`, `reports`, `blocks`, `seat_wanted`, `notifications`, `audit_log`, `events_outboxevent`, `events_processedevent`, `events_dailymetric`. The public reliability record is a materialised view over `reliability_events`. Full DDL is in the PRD; the Django models in `api/apps/*/models.py` are the implemented schema.

## Stack and architecture

- Web: Next.js (App Router), TypeScript, Tailwind, PWA, standalone server in Docker on the same VM. Ride pages are server-rendered with per-ride Open Graph images so WhatsApp previews work.
- API: Django + Django REST Framework, deployed with Docker Compose on one Oracle Always Free VM (`deploy/`). Django admin is the ops console for disputes, reports and admin verification.
- Jobs: one `run_scheduler` process (advisory lock) for the per-minute tick. Events: transactional outbox, relay to Kafka (KRaft, single node), idempotent consumers.
- Data: PostgreSQL 16, Redis (OTP rate limits, cache), Kafka (domain event log; never on the booking path).
- OTP: WhatsApp Cloud API (authentication template), SMS fallback through Message Central VerifyNow. Email + Web Push (VAPID) for everything else.

Where things live:
- `api/apps/core/policy.py`: pure fare, advance and cancellation arithmetic. `api/apps/bookings/services.py`: every booking, payment and waitlist write. `api/apps/bookings/sweeps.py`: time-driven state changes. `api/apps/notifications/`: rows, schedule, dispatcher. `api/apps/bookings/presenters.py`: JSON shapes and contact gating.
- `web/src/app/api/proxy` forwards browser calls to Django with the cookie token. `web/src/app/session` signs in and out. Server components call `api()` from `web/src/lib/server.ts`.
- Commands: `uv run pytest`, `uv run python manage.py run_scheduler`, `seed_reference_data`, `seed_demo` (DEBUG only). Web: `npm run dev`, `npm run build`, `npm run lint`.

Implementation decisions to keep:
- **Scheduled messages are rows, not delayed tasks.** Every reminder lives in `notifications`. A beat task runs every minute, claims due rows with `SELECT … FOR UPDATE SKIP LOCKED`, sends, marks sent. No one-off ETA tasks.
- **Seat counts use row locking.** Confirming an advance or accepting a waitlist offer locks the ride row, counts confirmed bookings, and confirms only if a seat is free, in one transaction.
- **Holds reserve seats.** `accepted`, `advance_claimed` and open waitlist offers count against capacity so two people never pay for one seat. Only `confirmed` bookings create reliability events. (Deliberate deviation, see `docs/PRODUCTION_PLAN.md`.)
- **Never raise inside a transaction after saving a state you want kept** (an expiry, a failed OTP attempt). Commit first, then raise. Tests cover both cases.
- Modular monolith. No microservices. Kafka distributes facts after commit; it never decides seat counts or replaces notification rows.

## Notification schedule (relative to departure)

| When | Who | Action | If ignored |
| --- | --- | --- | --- |
| On confirmation | Both | Shows exact cutoffs | n/a |
| 72 h | Passenger | "Still coming?" | Repeated at 48 h |
| 48 h | Both | Reconfirm | After 6 h: seat flagged at risk, waitlist alerted |
| 12 h | Both | Reconfirm + pickup details | Driver can call |
| Departure + 30 min | Driver | Mark no-show | None |
| Expected arrival | Both | "Did this trip happen?" | Reminder after 24 h |
| Refund due + 24 h | Passenger | "Refund received?" | Open dispute on driver profile |

## Conventions

- UI copy: plain, conversational, no em dashes.
- Write tests for every policy rule and status transition before changing them (`api/tests`, pytest with a frozen `clock` fixture).
- Ask before adding a dependency or a third-party service.
- Keep `README.md` and `PRD_REVIEW.md` in sync when a story's state changes.

## Open questions

- Real baseline late-cancellation rate (from the Diwali concierge test)
- Is 30% the right advance, or a fixed amount per seat?
- Source and upkeep of fuel cost and toll figures
- Whether Maharashtra carpool rules require a licence for a platform that takes no money
- Co-driver fare discount: fixed or per ride?
- OTP rollout: Meta Business verification and template approval, VerifyNow account and real-handset tests, and whether to register our own DLT sender ID later
- Sign-off on the decisions listed in `docs/PRODUCTION_PLAN.md`
- Route network: which via-routes to launch with, measured leg distances and confirmed tolls, Mappls account and key (see `docs/ROUTE_NETWORK_SPEC.md`)
