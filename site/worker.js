// MacXT download route: /download → the newest GitHub release of the private
// AgentiLoop/MacXT repo, streamed through the GitHub API with the token in the
// GITHUB_TOKEN secret. Served only to Mac browsers; everyone else gets an
// "Unavailable" page.
export default {
  async fetch(request, env, ctx) {
    const url = new URL(request.url);
    if (url.pathname !== "/download") return env.ASSETS.fetch(request);

    // iPadOS and iOS browsers also send "Mac OS X" in their user agent, so they are
    // excluded explicitly: MacXT runs on the Mac only.
    const ua = request.headers.get("User-Agent") || "";
    const isMac = /Macintosh/.test(ua) && !/iPhone|iPad|iPod|Mobile/.test(ua);
    if (!isMac) {
      return new Response(unavailableHTML(), {
        status: 403,
        headers: { "Content-Type": "text/html; charset=utf-8" },
      });
    }

    if (request.method !== "GET" && request.method !== "HEAD") {
      return new Response("Method not allowed", { status: 405 });
    }

    // Client is a Mac: let the GitHub API pick the newest release.
    const release = await fetch(
      "https://api.github.com/repos/AgentiLoop/MacXT/releases/latest",
      {
        headers: {
          Authorization: `Bearer ${env.GITHUB_TOKEN}`,
          Accept: "application/vnd.github+json",
          "User-Agent": "macxt-site",
        },
      },
    );
    if (!release.ok) return trouble("Could not look up the latest MacXT release", release.status);

    const meta = await release.json();
    const asset = (meta.assets || []).find((a) => /^MacXT-[\w.-]+-universal\.zip$/.test(a.name));
    if (!asset) return trouble("The latest MacXT release has no Mac download", 404);

    const file = await fetch(asset.url, {
      headers: {
        Authorization: `Bearer ${env.GITHUB_TOKEN}`,
        Accept: "application/octet-stream",
          "User-Agent": "macxt-site",
      },
    });
    if (!file.ok) return trouble("Could not fetch the MacXT download", file.status);

    const headers = new Headers();
    headers.set("Content-Type", "application/zip");
    headers.set("Content-Disposition", `attachment; filename="${asset.name}"`);
    const length = file.headers.get("Content-Length");
    if (length) headers.set("Content-Length", length);
    headers.set("Cache-Control", "no-store");

    return new Response(request.method === "HEAD" ? null : file.body, {
      status: 200,
      headers,
    });
  },
};

function unavailableHTML() {
  return `<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>MacXT — Download unavailable</title>
<style>
:root{color-scheme:dark}*{box-sizing:border-box}body{margin:0;min-height:100vh;min-height:100svh;display:grid;place-items:center;background:#10121b;color:#f4f4fa;font-family:system-ui,-apple-system,BlinkMacSystemFont,sans-serif}main{width:100%;max-width:560px;padding:48px 24px;text-align:center}h1{margin:0 0 16px;font-size:clamp(26px,5vw,40px);line-height:1.15;letter-spacing:-.03em;font-weight:650}p{margin:0;color:#b5bdcf;font-size:17px;line-height:1.6}a{color:#a9caff}
</style>
</head>
<body>
<main>
<h1>Download unavailable</h1>
<p>MacXT is a Mac app. It runs on macOS only, so there is no download for this computer. Open <a href="https://macxt.xcf.ai/download">macxt.xcf.ai/download</a> on a Mac.</p>
</main>
</body>
</html>`;
}

function trouble(message, status) {
  return new Response(`${message} (GitHub answered ${status}). Try again in a minute.`, {
    status: 502,
    headers: { "Content-Type": "text/html; charset=utf-8" },
  });
}
