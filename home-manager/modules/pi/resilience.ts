import type {
  AgentBeforeSettleEvent,
  BoundaryResult,
  ContextEvent,
  ExtensionAPI,
  ExtensionContext,
  SessionBoundaryDraft,
} from "@mariozechner/pi-coding-agent";

const CUSTOM_TYPE = "pi-resilience";
const STATE_TYPE = "pi-resilience-state";
const DEFAULT_STALL_TIMEOUT_MS = 10 * 60 * 1000;
const DEFAULT_CONTINUATION_LIMIT = 30;
const DEFAULT_BACKOFF_BASE_MS = 5 * 1000;
const DEFAULT_BACKOFF_MAX_MS = 5 * 60 * 1000;

type PendingRecovery = {
  reason: string;
  retryAt: number;
};

type RecoveryState = {
  attempts: number;
  goalId?: string;
  pending?: PendingRecovery;
};

type RequestState = {
  context: ExtensionContext;
  id: number;
  timer?: ReturnType<typeof setTimeout>;
};

let request: RequestState | undefined;
let nextRequestId = 0;
let watchdogReason: string | undefined;
let lastError = "";
let recovery: RecoveryState = { attempts: 0 };

function positiveInt(
  name: string,
  fallback: number,
  maximum = Number.MAX_SAFE_INTEGER,
): number {
  const value = Number.parseInt(process.env[name] ?? "", 10);
  return Number.isFinite(value) && value > 0
    ? Math.min(value, maximum)
    : fallback;
}

const stallTimeoutMs = positiveInt(
  "PI_RESILIENCE_STALL_TIMEOUT_MS",
  DEFAULT_STALL_TIMEOUT_MS,
);
const continuationLimit = positiveInt(
  "PI_RESILIENCE_MAX_CONTINUATIONS",
  DEFAULT_CONTINUATION_LIMIT,
  1000,
);
const backoffBaseMs = positiveInt(
  "PI_RESILIENCE_BACKOFF_BASE_MS",
  DEFAULT_BACKOFF_BASE_MS,
);
const backoffMaxMs = positiveInt(
  "PI_RESILIENCE_BACKOFF_MAX_MS",
  DEFAULT_BACKOFF_MAX_MS,
);
const ordinaryAutoContinue = /^(1|true|yes)$/i.test(
  process.env.PI_RESILIENCE_AUTOCONTINUE ?? "",
);

function clearRequest() {
  if (request?.timer) clearTimeout(request.timer);
  request = undefined;
}

function scheduleWatchdog(context: ExtensionContext) {
  clearRequest();
  const id = ++nextRequestId;
  const state: RequestState = { context, id };
  request = state;
  state.timer = setTimeout(() => {
    if (request?.id !== id || context.signal?.aborted || context.isIdle())
      return;
    watchdogReason = `provider stream had no parsed progress for ${Math.round(stallTimeoutMs / 60000)} minutes`;
    context.ui.notify(
      `Pi resilience: ${watchdogReason}; aborting this request and retrying.`,
      "warning",
    );
    try {
      context.abort();
    } catch {
      // The request may have settled between the timer check and abort().
    }
  }, stallTimeoutMs);
}

function touchRequest() {
  if (request) scheduleWatchdog(request.context);
}

function sessionEntries(context: ExtensionContext) {
  return (
    context.sessionManager.getBranch?.() ?? context.sessionManager.getEntries()
  );
}

function goalIsActive(context: ExtensionContext): boolean {
  return activeGoalId(context) !== undefined;
}

function activeGoalId(context: ExtensionContext): string | undefined {
  const entries = sessionEntries(context);
  for (let index = entries.length - 1; index >= 0; index -= 1) {
    const entry = entries[index] as any;
    if (entry.type === "custom" && entry.customType === "pi-goal") {
      return entry.data?.goal?.status === "active" &&
        typeof entry.data.goal.id === "string"
        ? entry.data.goal.id
        : undefined;
    }
  }
  return undefined;
}

function canContinueAutomatically(context: ExtensionContext): boolean {
  return goalIsActive(context) || ordinaryAutoContinue;
}

function loadRecoveryState(context: ExtensionContext): RecoveryState {
  const entries = sessionEntries(context);
  for (let index = entries.length - 1; index >= 0; index -= 1) {
    const entry = entries[index] as any;
    if (entry.type !== "custom" || entry.customType !== STATE_TYPE) continue;
    const attempts = Number(entry.data?.attempts);
    const pending = entry.data?.pending;
    return {
      attempts: Number.isInteger(attempts) && attempts >= 0 ? attempts : 0,
      ...(typeof entry.data?.goalId === "string"
        ? { goalId: entry.data.goalId }
        : {}),
      ...(typeof pending?.reason === "string" &&
      Number.isFinite(pending.retryAt)
        ? { pending: { reason: pending.reason, retryAt: pending.retryAt } }
        : {}),
    };
  }
  return { attempts: 0 };
}

function recoveryDraft(state: RecoveryState): SessionBoundaryDraft {
  return { type: "custom", customType: STATE_TYPE, data: state };
}

function pauseActiveGoal(pi: ExtensionAPI, context: ExtensionContext) {
  if (!goalIsActive(context)) return;
  pi.sendUserMessage("/goal pause", { expandPromptTemplates: true });
  context.abort();
}

function isTransientError(message: string): boolean {
  const normalized = message.toLowerCase();
  if (!normalized) return false;
  if (
    /(api key|authentication|unauthorized|forbidden|permission|invalid request|bad request|context window|content policy)/i.test(
      normalized,
    )
  ) {
    return false;
  }
  return /(408|409|425|429|500|502|503|504|connection|connect|econn|fetch failed|network|overload|rate.?limit|socket|stream|timeout|timed out|terminated|temporar)/i.test(
    normalized,
  );
}

function backoffMs(attempt: number): number {
  const exponential = Math.min(
    backoffMaxMs,
    backoffBaseMs * 2 ** Math.min(attempt - 1, 12),
  );
  return Math.max(1000, Math.round(exponential * (0.8 + Math.random() * 0.4)));
}

function recoveryMessage(reason: string, attempt: number): string {
  return [
    "Automatic Pi resilience recovery is continuing this task.",
    `The previous provider request was interrupted because ${reason}.`,
    `Recovery attempt ${attempt} is starting from the last persisted conversation state.`,
    "Do not repeat side effects blindly: inspect the current files and tool results first, then continue with the next unfinished action.",
  ].join("\n");
}

function failedAssistantEntryId(
  event: AgentBeforeSettleEvent,
): string | undefined {
  for (
    let index = event.context.contextEntries.length - 1;
    index >= 0;
    index -= 1
  ) {
    const entry = event.context.contextEntries[index].sourceEntry;
    if (
      entry.type === "message" &&
      entry.message.role === "assistant" &&
      entry.message.stopReason === "error"
    ) {
      return entry.id;
    }
  }
  return undefined;
}

function prepareRecovery(
  pi: ExtensionAPI,
  context: ExtensionContext,
  reason: string,
  failedEntryId?: string,
  boundaryContinuation = true,
): BoundaryResult | undefined {
  if (!canContinueAutomatically(context)) return undefined;
  if (recovery.attempts >= continuationLimit) {
    context.ui.notify(
      `Pi resilience reached its limit of ${continuationLimit} consecutive failed requests. The active Goal is being paused; inspect the provider, then run /goal resume.`,
      "error",
    );
    pauseActiveGoal(pi, context);
    return undefined;
  }

  const attempts = recovery.attempts + 1;
  const pending = { reason, retryAt: Date.now() + backoffMs(attempts) };
  recovery = {
    attempts,
    ...(activeGoalId(context) ? { goalId: activeGoalId(context) } : {}),
    pending,
  };
  context.ui.setStatus(CUSTOM_TYPE, `retry ${attempts}/${continuationLimit}`);

  const entries: SessionBoundaryDraft[] = [recoveryDraft(recovery)];
  if (failedEntryId)
    entries.push({
      type: "context_edit",
      targetId: failedEntryId,
      replacement: null,
    });

  // pi-goal may already have queued its continuation from agent_end. In that
  // case, attach the delay to the next provider request rather than queueing a
  // second turn or blocking the settlement boundary.
  if (context.hasPendingMessages()) return { entries };
  if (!boundaryContinuation) return { entries };

  entries.push({
    type: "custom_message",
    customType: CUSTOM_TYPE,
    content: recoveryMessage(reason, attempts),
    display: true,
    details: { attempts, reason },
  });
  return { entries, continue: true };
}

async function waitForPendingRetry(
  context: ExtensionContext,
): Promise<boolean> {
  const pending = recovery.pending;
  if (!pending) return true;
  if (!canContinueAutomatically(context)) return false;

  const delay = Math.max(0, pending.retryAt - Date.now());
  context.ui.setStatus(
    CUSTOM_TYPE,
    `retry ${recovery.attempts}/${continuationLimit} in ${Math.ceil(delay / 1000)}s`,
  );
  if (delay > 0 && context.signal) {
    if (context.signal.aborted) return false;
    await new Promise<void>((resolve) => {
      const timer = setTimeout(finish, delay);
      function finish() {
        clearTimeout(timer);
        context.signal?.removeEventListener("abort", finish);
        resolve();
      }
      context.signal?.addEventListener("abort", finish, { once: true });
    });
  }
  if (context.signal?.aborted || !canContinueAutomatically(context))
    return false;

  recovery = { attempts: recovery.attempts };
  return true;
}

function activeGoalObjective(context: ExtensionContext): string | undefined {
  const entries = sessionEntries(context);
  for (let index = entries.length - 1; index >= 0; index -= 1) {
    const entry = entries[index] as any;
    if (entry.type === "custom" && entry.customType === "pi-goal") {
      return entry.data?.goal?.status === "active" &&
        typeof entry.data.goal.objective === "string"
        ? entry.data.goal.objective
        : undefined;
    }
  }
  return undefined;
}

function isGoalContinuation(event: ContextEvent): boolean {
  for (let index = event.messages.length - 1; index >= 0; index -= 1) {
    const message = event.messages[index];
    if (message.role !== "user") continue;
    const text =
      typeof message.content === "string"
        ? message.content
        : message.content
            .filter((part) => part.type === "text")
            .map((part) => part.text)
            .join("\n");
    return text.startsWith("Continue working toward the active thread goal.");
  }
  return false;
}

function queueResume(pi: ExtensionAPI, context: ExtensionContext) {
  if (!goalIsActive(context) || context.hasPendingMessages()) return;
  if (
    recovery.attempts >= continuationLimit &&
    recovery.goalId === activeGoalId(context)
  ) {
    pauseActiveGoal(pi, context);
    return;
  }
  const content = recovery.pending
    ? recoveryMessage(recovery.pending.reason, recovery.attempts)
    : `Resume the active Pi goal from its persisted session state. Inspect the current files and recent tool results before choosing the next unfinished action.\n\nObjective: ${activeGoalObjective(context) ?? "(objective unavailable)"}`;
  pi.sendMessage(
    {
      customType: CUSTOM_TYPE,
      content,
      display: true,
      details: { resumed: true, attempts: recovery.attempts },
    },
    { triggerTurn: true, deliverAs: "followUp" },
  );
}

export default function piResilience(pi: ExtensionAPI) {
  pi.on("session_start", (event, context) => {
    clearRequest();
    watchdogReason = undefined;
    lastError = "";
    recovery = loadRecoveryState(context);
    const goalId = activeGoalId(context);
    if (goalId && recovery.goalId && goalId !== recovery.goalId) {
      recovery = { attempts: 0, goalId };
      pi.appendEntry(STATE_TYPE, recovery);
    }
    if (event.reason === "startup" || event.reason === "resume") {
      queueMicrotask(() => queueResume(pi, context));
    }
  });

  pi.on("before_provider_request", (_event, context) => {
    scheduleWatchdog(context);
  });

  pi.on("after_provider_response", () => touchRequest());
  pi.on("provider_stream_event", () => touchRequest());
  pi.on("message_update", (event) => {
    if (event.message.role === "assistant") touchRequest();
  });

  pi.on("context", async (event, context) => {
    const goalId = activeGoalId(context);
    if (goalId && recovery.goalId && goalId !== recovery.goalId) {
      recovery = { attempts: 0, goalId };
      pi.appendEntry(STATE_TYPE, recovery);
    }
    if (
      recovery.attempts >= continuationLimit &&
      recovery.goalId &&
      isGoalContinuation(event)
    ) {
      if (goalId && recovery.goalId === goalId) pauseActiveGoal(pi, context);
      else context.abort();
      return;
    }
    const hadPendingRetry = recovery.pending !== undefined;
    if (await waitForPendingRetry(context)) {
      if (hadPendingRetry) pi.appendEntry(STATE_TYPE, recovery);
      context.ui.setStatus(CUSTOM_TYPE, "");
      return;
    }
    if (hadPendingRetry) context.abort();
  });

  pi.on("message_end", (event) => {
    if (
      event.message.role === "custom" &&
      event.message.customType === "pi-goal-event"
    ) {
      const details = event.message.details as
        { kind?: string; goal?: { id?: string; status?: string } } | undefined;
      if (details?.kind === "active" || details?.kind === "resumed") {
        recovery = {
          attempts: 0,
          ...(typeof details.goal?.id === "string"
            ? { goalId: details.goal.id }
            : {}),
        };
        pi.appendEntry(STATE_TYPE, recovery);
      }
    }
    if (event.message.role !== "assistant") return;
    clearRequest();
    if (event.message.stopReason === "error") {
      lastError = event.message.errorMessage ?? "";
      return;
    }
    if (event.message.stopReason !== "aborted" && recovery.attempts > 0) {
      lastError = "";
      recovery = {
        attempts: 0,
        ...(recovery.goalId ? { goalId: recovery.goalId } : {}),
      };
      pi.appendEntry(STATE_TYPE, recovery);
    }
  });

  pi.on("tool_execution_start", () => clearRequest());

  pi.on("agent_before_settle", (event, context) => {
    if (event.outcome !== "error" || !isTransientError(lastError)) return;
    return prepareRecovery(
      pi,
      context,
      lastError,
      failedAssistantEntryId(event),
    );
  });

  pi.on("agent_settled", (_event, context) => {
    clearRequest();
    context.ui.setStatus(CUSTOM_TYPE, "");
    const reason = watchdogReason;
    watchdogReason = undefined;
    if (!reason) return;

    const result = prepareRecovery(pi, context, reason, undefined, false);
    if (!result) return;
    pi.appendEntry(STATE_TYPE, recovery);
    if (!context.hasPendingMessages()) {
      pi.sendMessage(
        {
          customType: CUSTOM_TYPE,
          content: recoveryMessage(reason, recovery.attempts),
          display: true,
          details: { attempts: recovery.attempts, reason },
        },
        { triggerTurn: true, deliverAs: "followUp" },
      );
    }
  });

  pi.on("session_shutdown", () => clearRequest());
}
