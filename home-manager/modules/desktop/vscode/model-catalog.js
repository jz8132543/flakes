import { readFile } from "node:fs/promises";

const defaultCatalogPath = "@KILO_MODEL_CATALOG@";
const reasoningEfforts = [
  "none",
  "minimal",
  "low",
  "medium",
  "high",
  "xhigh",
  "max",
];
const imageInputModels = new Set(["omni/gpt-6.3-astra", "auto/gpt-6.3-astra"]);

function modelDefinition(id) {
  return {
    id,
    name: id,
    reasoning: true,
    variants: Object.fromEntries(
      reasoningEfforts.map((effort) => [effort, { reasoningEffort: effort }]),
    ),
    ...(imageInputModels.has(id)
      ? {
          attachment: true,
          modalities: { input: ["text", "image"], output: ["text"] },
        }
      : {}),
  };
}

function addRequestedModels(provider) {
  provider.models = {
    ...provider.models,
    ...Object.fromEntries(
      [...imageInputModels].map((id) => [id, modelDefinition(id)]),
    ),
  };
}

function applyMagpieCatalog(config, catalog) {
  const provider = config.provider?.api;
  if (!provider) return;
  if (!Array.isArray(catalog.models)) throw new Error("invalid model catalog");

  const catalogModels = [...new Set(catalog.models)].filter(
    (id) => typeof id === "string" && id.length > 0,
  );
  if (catalogModels.length === 0) throw new Error("empty model catalog");

  const models = Object.fromEntries(
    [...new Set([...catalogModels, ...imageInputModels])].map((id) => [
      id,
      modelDefinition(id),
    ]),
  );
  provider.models = models;
}

export const MagpieModelCatalog = async () => ({
  async config(config) {
    const provider = config.provider?.api;
    if (!provider) return;
    addRequestedModels(provider);

    try {
      const catalogPath = process.env.KILO_MODEL_CATALOG || defaultCatalogPath;
      const catalog = JSON.parse(await readFile(catalogPath, "utf8"));
      applyMagpieCatalog(config, catalog);
    } catch (error) {
      console.warn(
        "Kilo could not load the Magpie model catalog; keeping configured models",
        error,
      );
    }
  },
});
