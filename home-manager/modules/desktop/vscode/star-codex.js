export const StarCodex = async () => ({
  async config(config) {
    const options = config.provider?.star?.options;
    if (!options?.headers?.["User-Agent"] || !options.headers.originator)
      return;

    const send = options.fetch ?? globalThis.fetch;
    options.fetch = (input, init) => {
      const headers = new Headers(
        init?.headers ?? (input instanceof Request ? input.headers : undefined),
      );
      headers.set("User-Agent", options.headers["User-Agent"]);
      headers.set("originator", options.headers.originator);
      headers.set("Accept", "text/event-stream");
      headers.delete("X-Title");
      headers.delete("HTTP-Referer");
      return send(input, { ...init, headers });
    };
  },
});
