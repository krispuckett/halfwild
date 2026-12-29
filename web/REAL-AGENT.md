# A real agent in the browser

Nothing here is built. `example.html` runs on practice replies, and this is a note on how a page could reach the agent on your Mac.

## Why a page can’t call the server today

`server/server.ts` answers phones it has paired. Every call carries a token that belongs to one phone, and anything else gets a 404. It also sends no headers that let another site read its answers, so a page on some other address can’t use it even with a token. Both are good defaults, since that server can reach your agent, your threads and your to-dos.

## How it could work

**The Mac serves the page.** The server that has the agent also hands out this folder, at something like `https://your-mac.your-tailnet.ts.net/web/`. The page and the calls then share one address, so the browser allows them and the server never has to open itself to other sites. It’s reachable only on your own Tailscale network, the way the phone’s calls are now.

**The browser pairs like a phone does.** `./halfwild pair` already makes a code that lasts 10 minutes and works once. A page could ask for that code and trade it for a pairing of its own, listed with the phones and removable like one.

**The token stays out of the page’s reach.** A phone keeps its token in the Keychain, and a browser has nothing like that. The server should set it as a cookie marked `HttpOnly`, `Secure` and `SameSite=Strict`, which scripts can’t read. Because a browser sends cookies by itself, the server should also check the `Origin` of every call that changes something, and send a strict Content-Security-Policy with the page.

**The stream already fits.** `POST threads/:id/messages` answers with the events in KIT.md, and `Halfwild.read` reads them as they are. `answer` in the page becomes one `fetch`, the threads come from `GET threads`, and Stop calls `POST threads/:id/stop` with the same `clientId`.

## What to settle first

- Whether a browser should be able to do everything a phone can. Starting with threads and replies would be safer.
- How long a pairing lasts on a computer other people use.
- What happens when a reply is running and the tab closes. The server finishes the reply on its own, so the page only has to ask for the thread again.

Don’t put the server on the open internet for this, and don’t paste a phone’s token into a page.
