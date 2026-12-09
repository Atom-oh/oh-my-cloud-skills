# Remarp cloud sharing: sign-in, publishers and external PDF links

Date: 2026-12-01. Status: superseded by the presentation platform design (`docs/superpowers/specs/2026-12-04-presentation-platform-design.md` in the `Atom-oh/reactive_presentation` repository). Scope: `tools/remarp-mac` and a new AWS service.

## What changed

- All decks are public: no sign-in is needed to view them.
- No external PDF links.
- Any user of the pool can publish.
- A deck has an owner plus editors.
- The API is a Lambda function URL behind CloudFront with origin access control, instead of API Gateway.
- The platform, not the Mac app or a repository, is the source of published decks.

## Goal

Teams share Remarp decks through an AWS service. Signed-in colleagues open the live HTML
deck. A publisher may share a deck outside the team as a PDF through a signed link that
needs no sign-in. The Mac app keeps working without sign-in for local editing and
presenting.

## Decisions from the user (2026-12-01)

| Topic | Decision |
|---|---|
| Who shares | Team colleagues and external audiences |
| Accounts | The existing ttobak Cognito user pool. Self sign-up stays disabled; admins add users |
| Hosting | AWS, defined with CDK |
| External audience | No sign-in. They receive a signed URL |
| Who may share externally | Only publishers decide whether a deck is shared outside |
| Viewing without sign-in | PDF only. The HTML deck, its sources and its notes are never served without sign-in |

## Current state

- The Mac app edits and presents locally without any account
  (`app/workspace.py`, `app/Presentation.swift`).
- `service/server.py` stores immutable versions in SQLite. A service create key creates a
  deck and a per-deck edit key publishes to it. Anyone who knows `/d/<slug>/` sees the HTML.
  There are no users, roles or visibility settings.
- The ttobak pool (`ttobak/infra/lib/auth-stack.ts`) has `selfSignUpEnabled: false`,
  guarded by a test, and already serves several app clients, including a native companion
  client whose callback URLs live in SSM.

## Roles and access

| Who | How they are identified | Can do |
|---|---|---|
| Anonymous | Nothing | Nothing except open an external share link: PDF only |
| Member | Signed in to the ttobak pool | See decks shared with the organisation or granted to them, as HTML; publish their own decks |
| Editor of a deck | Grant on that deck | Publish new versions of it |
| Owner | Created the deck | Grant viewers and editors, set its visibility, delete it |
| Publisher | Member of the Cognito group `remarp-publishers` (admin-assigned) | Create, list and revoke external PDF links for decks they may view |

Deck visibility for signed-in users is `private` (owner and grants) or `org` (every member).
External sharing is a separate act by a publisher, recorded per link, never a visibility
level. A publisher who is not the owner needs the owner's permission: the owner sets
`externalSharing: allowed` on the deck (default `off`).

## What is stored

Each published version is immutable. A version holds:

- `public/`: the audience HTML bundle the app already builds (notes stripped, CSP added).
- `deck.pdf`: one page per slide, rendered by the Mac app at publish time (see below).
- `private.json`: sources, assets and the editor map with notes, as the app keeps in
  `data.json` today.

Storage:

- S3, one private bucket, Block Public Access on, SSE-KMS.
  - `decks/<deckId>/<rev>/public/...` and `decks/<deckId>/<rev>/deck.pdf` are readable
    only through CloudFront (origin access control).
  - `decks/<deckId>/<rev>/private.json` and `blobs/<sha256>` are never reachable through
    CloudFront. The bucket policy grants the CloudFront service principal only the
    `public/` and `deck.pdf` keys, conditioned on the distribution ARN.
- DynamoDB, KMS-encrypted:
  - `Decks`: deckId, ownerSub, title, headRev, visibility, externalSharing.
  - `Grants`: deckId, userSub, role (viewer or editor).
  - `Versions`: deckId, rev, requestId, contentHash, createdBy, createdAt.
  - `Shares`: tokenHash, deckId, rev, createdBy, expiresAt, revoked, plus a TTL attribute
    so expired links are deleted.
  - User identifiers are Cognito `sub` values. Display names and e-mail come from Cognito
    when needed and are not stored. If a later change stores e-mail, the PII rules apply
    (KMS and TTL).

## Flows

### Sign in (Mac app)

Optional. The app opens the Cognito hosted UI in the browser with authorization code and
PKCE, receives the code on a loopback or custom-scheme callback, and keeps the refresh token
in the Keychain. Signed out, the app behaves as it does today.

### Publish (Mac app, signed in)

1. The app builds the audience bundle and renders `deck.pdf` (below).
2. `POST /decks/{id}/versions` with a manifest of `{path: sha256, size}` and the base rev.
   The API checks that the caller is the owner or an editor and returns presigned S3 PUT
   URLs for blobs it does not have yet. Large bundles never pass through API Gateway.
3. The app uploads the missing blobs.
4. `POST /decks/{id}/versions/commit` with the same base rev and a request id. A
   conditional DynamoDB write makes this the next rev only if the head is still the base
   rev (the 409 conflict the current server gives). A repeated request id returns the
   version it already made. The commit copies the blobs to the version prefix server-side.

### View as a member (browser)

`https://<domain>/d/<deckId>/` signs the user in with the hosted UI (a separate web app
client). The API checks access and sets CloudFront signed cookies scoped to
`/v/<deckId>/<rev>/*` with a short lifetime, then redirects to the version's `index.html`.
The bundle is static, so this keeps relative assets working without a proxy.

### External share (publisher)

1. In the Mac app or web, the publisher chooses a deck version, an expiry (default 7 days,
   maximum set by the service, for example 90 days) and an optional label.
2. `POST /decks/{id}/shares` checks group membership and the deck's `externalSharing`
   setting, creates a random 256-bit token, stores only its hash, and returns
   `https://<domain>/s/<token>`.
3. Opening the link: a Lambda checks that the token exists, is unexpired and is not revoked,
   then answers with a 302 to a CloudFront signed URL for that version's `deck.pdf` that
   lasts a few minutes.
4. Revoking sets `revoked`. New opens fail at once. A signed URL already handed out expires
   within its few minutes. Rotating the CloudFront key group invalidates everything.

The link is pinned to the version it was created for. Publishing a new version does not
change what external viewers see until a publisher shares it.

## PDF rendering

The Mac app renders the PDF so that it matches what the audience saw. For each slide it
shows the slide at its last step, takes a WebKit snapshot at 1920 × 1080 and adds it as a
page with PDFKit. Pages are images, like the deck's screenshot PPTX export, so canvas and
scene animations appear as they look on screen. Notes never enter the PDF. The service
does not render PDFs, so it needs no headless browser.

## Signing keys and secrets

The CloudFront key group's public key is part of the stack. Its private key lives in
Secrets Manager and only the share and cookie Lambdas may read it. No secret is placed in
environment variables. The user pool id and client ids come from SSM parameters.

## Using the ttobak pool

The Remarp stack imports the pool by id and creates, on that pool, its own app clients (Mac
native with PKCE, web) and the `remarp-publishers` group. ttobak's code stays unchanged and
self sign-up stays off. Remarp owns and can remove what it adds. This needs the ttobak
owners' agreement because the pool is theirs. If they prefer, ttobak's `auth-stack.ts` can
define the clients and the group instead.

## AWS mandates (repository rules)

- S3 Block Public Access stays on; only CloudFront reads objects, through OAC with a
  `SourceArn` condition. No `Principal: "*"` anywhere.
- The API sits behind CloudFront with a Cognito authorizer; no Lambda function URL with
  `AuthType: NONE`. The share-link Lambda is reached through API Gateway, not a function URL.
- Serverless only, so there are no security groups or `0.0.0.0/0` ingress.
- Secrets in Secrets Manager or SSM, never in environment variables.
- DynamoDB tables with KMS; tables that would hold PII also get TTL.
- IAM grants name their resources; any wildcard resource has a restrictive condition.
- CloudTrail logs are not deleted.

## Mac app changes

- Account section: sign in, sign out, the signed-in user and whether they are a publisher.
- Publish to the cloud replaces the edit-key dialog when signed in. The edit-key flow and
  `service/server.py` stay for local testing.
- Share dialog for owners: visibility (`private` or `org`), grants, `externalSharing`.
- Publisher dialog: create, copy, list and revoke external PDF links.
- Open from the cloud: list decks the user may see and open one as an editable or read-only
  working copy, as `download` does today.

## Phases

1. Service core: CDK stack (S3, CloudFront, API, DynamoDB, Lambdas), versions and
   concurrency, member HTML viewing with signed cookies. Security pre-check before deploy.
2. Mac app sign-in and cloud publish, including PDF rendering.
3. Sharing: grants, visibility, publisher group, external PDF links and revocation.
4. Web pages: deck list for members and an expired or revoked link page.

## Open questions

1. Where the service code lives: a new `tools/remarp-cloud/` in this repository, or its own
   repository.
2. Whether the Remarp stack may add clients and a group to the ttobak pool, or ttobak
   defines them.
3. The domain name and the AWS account and region.
4. The maximum external link lifetime, and whether publishers may share the latest version
   instead of a pinned one.
5. Whether an owner who is not a publisher may still see the external links others made.
