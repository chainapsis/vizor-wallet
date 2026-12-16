// Workers Static Assets returns a whole file for a Range request. Serve the
// requested bytes from the same immutable MP4 so browsers can seek directly.
export default {
  async fetch(request, env) {
    const source = new Request(request);
    source.headers.delete("Range");
    source.headers.delete("If-Range");
    const file = await env.ASSETS.fetch(source);
    if (file.status !== 200 || file.headers.get("Content-Type") !== "video/mp4") return file;

    const headers = new Headers(file.headers);
    headers.set("Accept-Ranges", "bytes");
    const range = request.headers.get("Range");
    const validator = request.headers.get("If-Range");
    if (!range || request.method !== "GET" || (validator && validator !== headers.get("ETag"))) {
      return new Response(file.body, { headers });
    }
    const match = /^bytes=(\d{0,16})-(\d{0,16})$/.exec(range);
    const bytes = await file.arrayBuffer();
    const size = bytes.byteLength;
    const [, lo, hi] = match ?? [];
    const start = lo ? Number(lo) : Math.max(0, size - Number(hi));
    const end = lo && hi ? Math.min(Number(hi) + 1, size) : size;
    if ((!lo && !hi) || !(start < end)) {
      return new Response(null, { status: 416, headers: { "Content-Range": "bytes */" + size } });
    }
    headers.set("Content-Range", `bytes ${start}-${end - 1}/${size}`);
    headers.set("Content-Length", String(end - start));
    return new Response(bytes.slice(start, end), { status: 206, headers });
  },
};
