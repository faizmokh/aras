// Static assets are served first. Release/README.md defines the tag and ZIP names.
const releases = "https://github.com/faizmokh/aras/releases";

async function latestBuild() {
  const response = await fetch(releases + "/latest", {
    method: "HEAD",
    redirect: "manual",
    headers: { "User-Agent": "Aras-Downloads" },
  });
  const location = response.headers.get("Location");
  if (location) {
    const match = new URL(location, releases).pathname.match(/^\/faizmokh\/aras\/releases\/tag\/build-(\d+)$/);
    if (match) return match[1];
  }
  throw new Error("No build tag in release redirect");
}

async function versionResponse() {
  const feed = await fetch(releases + "/latest/download/appcast.xml", {
    headers: { "User-Agent": "Aras-Downloads" },
    signal: AbortSignal.timeout(5000),
  });
  if (!feed.ok) throw new Error("Release feed unavailable");
  const xml = await feed.text();
  const version = xml.match(/<sparkle:shortVersionString>\s*(\d+(?:\.\d+)*)\s*<\/sparkle:shortVersionString>/)?.[1];
  if (!version) throw new Error("Missing release version");
  return Response.json({ version }, { headers: { "Cache-Control": "public, max-age=60" } });
}

export default {
  async fetch(request) {
    const path = new URL(request.url).pathname;
    if (path !== "/download" && path !== "/version") {
      return new Response("Not found", { status: 404 });
    }
    if (!["GET", "HEAD"].includes(request.method)) {
      return new Response(null, { status: 405, headers: { Allow: "GET, HEAD" } });
    }

    try {
      if (path === "/version") return await versionResponse();
      const build = await latestBuild();
      return new Response(null, {
        status: 302,
        headers: {
          Location: releases + "/download/build-" + build + "/Aras-" + build + ".zip",
          "Cache-Control": "no-store",
        },
      });
    } catch {
      if (path === "/version") return new Response(null, { status: 503 });
      return new Response("The download is temporarily unavailable. Please try again shortly.", {
        status: 503,
        headers: { "Retry-After": "30", "Cache-Control": "no-store" },
      });
    }
  },
};
