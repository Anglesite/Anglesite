// Written by Anglesite: the site's Worker, and the classes of a Worker it replaced, whose data stays.
import { DurableObject } from "cloudflare:workers";

export * from "../../worker/worker.ts";
export { default } from "../../worker/worker.ts";
export class RemoteStorageObject extends DurableObject {}
export class WebAuthnObject extends DurableObject {}
