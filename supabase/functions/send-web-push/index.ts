import { makeHandler } from "./sender.ts";

Deno.serve(makeHandler((name) => Deno.env.get(name)));
