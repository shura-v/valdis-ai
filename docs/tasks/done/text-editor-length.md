## Chat composer text length clamp

The chat composer must cap user text client-side so a single prompt can’t exceed realtime chunk limits.

- **Cap:** 64 KiB of UTF‑8 data per message.
- **Scope:** implement solely inside the SwiftUI `TextEditor` binding (e.g. `onChange` that truncates overflow). No duplicate validation in reducers, transport, or server.
- **UX:** when texting exceeds the limit, silently trim the trailing content and keep the cursor at the end so the user immediately sees that the composer stopped growing.

This ensures outbound messages always fit under the 900 KiB realtime ceiling (with plenty of headroom for metadata and future chunk headers) without complicating the networking stack.
