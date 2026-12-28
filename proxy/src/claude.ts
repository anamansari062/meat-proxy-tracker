import Anthropic from "@anthropic-ai/sdk";
import { betaZodOutputFormat } from "@anthropic-ai/sdk/helpers/beta/zod";
import { instructionsFor, MODEL, QuizOutput, type QuizRequest, userContent } from "./quiz";

export type GenerationResult =
  | { kind: "quiz"; output: QuizOutput; model: string }
  | { kind: "refused" }
  | { kind: "incomplete" }
  | { kind: "busy"; retryAfter?: string }
  | { kind: "failed" };

export type Generate = (request: QuizRequest) => Promise<GenerationResult>;

export function claudeGenerator(apiKey: string, modelOverride?: string): Generate {
  const model = modelOverride?.trim() || MODEL;
  // Single retry covers a transient blip without multiplying spend on repeated failures.
  const client = new Anthropic({ apiKey, maxRetries: 1, timeout: 120_000 });
  return async (request) => {
    try {
      const response = await client.beta.messages.parse({
        model,
        max_tokens: 8192,
        output_config: { effort: "medium", format: betaZodOutputFormat(QuizOutput) },
        // A safety-classifier false positive on someone's code retries on Anthropic's recommended model instead of failing.
        betas: ["server-side-fallback-2026-07-01"],
        fallbacks: "default",
        system: instructionsFor(request.project_kind),
        messages: [{ role: "user", content: userContent(request) }],
      });
      if (response.stop_reason === "refusal") return { kind: "refused" };
      if (response.stop_reason === "max_tokens" || !response.parsed_output) return { kind: "incomplete" };
      return { kind: "quiz", output: response.parsed_output, model: response.model };
    } catch (error) {
      if (error instanceof Anthropic.RateLimitError) return { kind: "busy", retryAfter: error.headers?.get("retry-after") ?? undefined };
      if (error instanceof Anthropic.InternalServerError) return { kind: "busy" };
      if (error instanceof Anthropic.APIConnectionError) return { kind: "busy" };
      if (error instanceof Anthropic.APIError) console.error(`Claude API error ${error.status}`);
      else console.error("Quiz generation failed");
      return { kind: "failed" };
    }
  };
}
