/** Stands in for the runtime's `cloudflare:workers` module (vitest.config.ts). */
export class DurableObject {
  constructor(
    protected ctx: unknown,
    protected env: unknown,
  ) {}
}
