import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";

type ModelResponse = {
  data?: Array<{
    id?: unknown;
    context_length?: unknown;
    max_tokens?: unknown;
  }>;
};

const baseUrl = "http://127.0.0.1:@LLAMA_SWAP_PORT@/v1";

export default function (pi: ExtensionAPI) {
  pi.registerProvider("strata", {
    name: "Local llama-swap",
    baseUrl,
    api: "openai-completions",
    apiKey: "sk-local",
    models: [],
    async refreshModels({ signal }) {
      const response = await fetch(`${baseUrl}/models`, { signal });
      if (!response.ok) {
        throw new Error(
          `llama-swap model discovery failed with HTTP ${response.status}`,
        );
      }

      const payload = (await response.json()) as ModelResponse;
      if (!Array.isArray(payload.data)) {
        throw new Error(
          "llama-swap model discovery returned an invalid catalog",
        );
      }

      return payload.data
        .filter(
          (model): model is typeof model & { id: string } =>
            typeof model.id === "string" && model.id.length > 0,
        )
        .map(({ id, context_length, max_tokens }) => ({
          id,
          name: id,
          reasoning: false,
          input: ["text" as const],
          cost: { input: 0, output: 0, cacheRead: 0, cacheWrite: 0 },
          contextWindow:
            typeof context_length === "number" ? context_length : 1048576,
          maxTokens: typeof max_tokens === "number" ? max_tokens : 8192,
        }));
    },
  });
}
