// Reads a stream of Server-Sent Events from a model's API, one JSON event at a time.

/** Each event's `data`, parsed. "[DONE]" and comments are left out. A line that isn't JSON throws. */
export async function* sse(body: AsyncIterable<Uint8Array> | ReadableStream<Uint8Array>): AsyncGenerator<any> {
  const decoder = new TextDecoder();
  let buffer = "";
  let data: string[] = [];
  const event = () => {
    const text = data.join("\n");
    data = [];
    return text && text !== "[DONE]" ? [JSON.parse(text)] : [];
  };
  const line = (text: string) => {
    if (!text) return event();
    if (text.startsWith("data:")) data.push(text.slice(5).replace(/^ /, ""));
    return [];
  };
  for await (const chunk of body as AsyncIterable<Uint8Array>) {
    buffer += decoder.decode(chunk, { stream: true });
    // A carriage return at the very end may be half of a line break, so it waits for the next chunk.
    let end;
    while ((end = buffer.match(/\r\n|\n|\r(?!$)/))) {
      const text = buffer.slice(0, end.index);
      buffer = buffer.slice(end.index! + end[0].length);
      yield* line(text);
    }
  }
  // Some servers close without the last blank line.
  yield* line((buffer + decoder.decode()).replace(/\r$/, ""));
  yield* event();
}
