import type {
  ExtensionAPI,
  ProviderModelConfig,
} from "@earendil-works/pi-coding-agent";

type ModelsResponse = {
  data?: Array<{ id?: unknown }>;
};

const thinkingLevelMap = {
  off: "none",
  minimal: "minimal",
  low: "low",
  medium: "medium",
  high: "high",
  xhigh: "xhigh",
  max: "max",
} as const;

export default function (pi: ExtensionAPI) {
  pi.registerProvider("gateway", {
    name: "Remote Gateway",
    baseUrl: "https://api.dora.im/v1",
    api: "openai-completions",
    apiKey: "!cat /run/pi/gateway-key",
    models: [],
    async refreshModels({ signal, stored, allowNetwork, credential, publish }) {
      const cached = (stored?.models ?? []) as ProviderModelConfig[];
      if (!allowNetwork || signal.aborted) return cached;
      if (credential?.type !== "api_key" || !credential.key) {
        throw new Error("Magpie model discovery requires an API key");
      }

      const response = await fetch("https://api.dora.im/v1/models", {
        signal,
        headers: { Authorization: `Bearer ${credential.key}` },
      });
      if (!response.ok) {
        throw new Error(
          `Magpie model discovery failed with HTTP ${response.status}`,
        );
      }

      const payload = (await response.json()) as ModelsResponse;
      if (!Array.isArray(payload.data)) {
        throw new Error("Magpie model discovery returned an invalid catalog");
      }

      const ids = new Set<string>();
      for (const model of payload.data) {
        if (typeof model?.id === "string" && model.id.trim()) ids.add(model.id);
      }
      if (ids.size === 0) {
        throw new Error("Magpie model discovery returned no usable models");
      }
      const models: ProviderModelConfig[] = Array.from(ids, (id) => ({
        id,
        name: id,
        reasoning: true,
        thinkingLevelMap,
        input: ["text"],
        cost: { input: 0, output: 0, cacheRead: 0, cacheWrite: 0 },
        contextWindow: 1048576,
        maxTokens: 32768,
        compat: { supportsReasoningEffort: true, thinkingFormat: "openai" },
      }));

      if (signal.aborted) return cached;
      await publish({
        persist: {
          models: models as never,
          checkedAt: Date.now(),
        },
      });
      return models;
    },
  });
}
