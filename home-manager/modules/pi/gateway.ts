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

      const response = await fetch("https://api.dora.im/v1/models", {
        signal,
        headers: credential?.key
          ? { Authorization: `Bearer ${credential.key}` }
          : undefined,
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

      const models: ProviderModelConfig[] = payload.data
        .filter(
          (model): model is typeof model & { id: string } =>
            typeof model.id === "string" && model.id.length > 0,
        )
        .map(({ id }) => ({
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
