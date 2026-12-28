import { describe, expect, it } from "vitest";
import { INSTRUCTIONS, instructionsFor, parseQuizRequest } from "../src/quiz";

const base = { project: "app", user_messages: [{ text: "Add login" }], code: [{ path: "auth.ts", excerpt: "export function login() {}" }] };

describe("project kind", () => {
  it("accepts the kinds the app sends and rejects others", () => {
    for (const kind of ["production", "research", "prototype"]) expect(parseQuizRequest({ ...base, project_kind: kind })?.project_kind).toBe(kind);
    expect(parseQuizRequest(base)).not.toBeNull();
    expect(parseQuizRequest({ ...base, project_kind: "game" })).toBeNull();
  });

  it("focuses the system prompt on the kind without loosening grounding", () => {
    expect(instructionsFor("production")).toContain("scalability");
    expect(instructionsFor("research")).toContain("reproducibility");
    expect(instructionsFor(undefined)).toBe(instructionsFor("prototype"));
    for (const kind of ["production", "research", "prototype"] as const) {
      expect(instructionsFor(kind).startsWith(INSTRUCTIONS)).toBe(true);
      expect(instructionsFor(kind)).toContain("must still be supported by the supplied code");
    }
  });
});
