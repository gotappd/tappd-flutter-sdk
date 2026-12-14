# In-app messages and banners for Flutter: what it takes

Status: not in 0.1.0. Push and email cover the Loyalmate pilot; this is the plan for when in-app messages are needed.

## Why it wasn't ported in this pass

The React Native rendering is about 4,500 lines of React Native views, not shared logic:

| RN file | Lines | What it does |
|---|---|---|
| `src/index.ts` (IAM part) | ~1,300 | Fetch, cache, triggers, one-at-a-time queue, polling, tracking |
| `renderers/MessageRenderer.tsx` | 1,319 | Layouts: banner, popup, modal, full screen, notification; pages, animation |
| `renderers/BlockRenderer.tsx` | 1,246 | Blocks: image, text, button, html (WebView), row, form, input, spacer, countdown |
| `renderers/GameBlocks.tsx` + `iamGames.ts` | 2,120 | Wheel, scratch card, gift box games |
| `types/inAppMessage.ts`, layout helpers | ~700 | Message schema, canvas layout, priority |

None of the views carry over to Flutter; each needs a widget rewrite and visual testing against the editor's preview so messages look the same on both SDKs.

## What can be reused as is

The API needs no change. The Flutter SDK already has the HTTP client, queue, identity and sessions these calls need:

- `GET /in-app-messages` (`X-App-Id` header, `userId` and `externalId` query parameters)
- `POST /in-app-messages/:id/delivered`, `/interactions` (`opened`, `clicked`), `/dismiss`, `/play`
- `POST /bridge/action`, `/bridge/capture` (form blocks)
- `/track` already returns `data.inAppMessages` for event-triggered messages; the Flutter SDK ignores it today.
- IAM sync pushes (`tappd_message_type: iam_sync | iam_test`, `iamId`) already arrive through `TappdPushMessage`.

## Suggested phases

1. **Engine, no UI** (~2–3 days): port fetch, cache with `expiresAt`, triggers (`immediate`, `delay`, `event`), priority order, one-at-a-time lock, shown-once list, polling while active, delivered/opened/clicked/dismiss tracking, IAM sync pushes. Expose `onInAppMessage` so an app can render messages itself. Unit-testable with the existing fake server.
2. **Default renderer, core blocks** (~4–6 days): `TappdInAppMessageHost` widget placed above the app's navigator (an `Overlay` entry). Layouts popup, modal, full screen, banner, notification. Blocks image, text, button (deep link, URL, dismiss, next page), row, spacer, countdown. Workspace brand settings for colors and fonts.
3. **HTML and forms** (~2–3 days): `html` block with `webview_flutter` (adds a native dependency, so make it an optional import like `firebase.dart`); form and input blocks posting to `/bridge/capture`.
4. **Games** (~3–4 days): wheel, scratch card, gift box with `CustomPainter`, reusing the `/play` result handling.
5. **Banners** (~1–2 days): `TappdBanner(selector: ...)` widget backed by `GET /banners` and the display, click and dismiss endpoints.

Testing: golden tests per layout and block against fixtures exported from the editor, plus a run on an Android emulator and an iOS simulator.
