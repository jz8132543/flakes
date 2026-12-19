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

function applyMagpieCatalog(config, catalog) {
  const provider = config.provider?.api;
  if (!provider) return;
  if (!Array.isArray(catalog.models)) throw new Error("invalid model catalog");

  const variants = Object.fromEntries(
    reasoningEfforts.map((effort) => [effort, { reasoningEffort: effort }]),
  );
  const models = Object.fromEntries(
    [...new Set(catalog.models)]
      .filter((id) => typeof id === "string" && id.length > 0)
      .map((id) => [id, { id, name: id, reasoning: true, variants }]),
  );
  if (Object.keys(models).length === 0) throw new Error("empty model catalog");
  provider.models = models;
}

export const MagpieModelCatalog = async () => ({
  async config(config) {
    if (!config.provider?.api) return;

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
