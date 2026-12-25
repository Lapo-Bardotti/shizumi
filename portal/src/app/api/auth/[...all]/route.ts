import { toNextJsHandler } from "better-auth/next-js";
import { auth } from "@/lib/auth";

// Built per call so the module can be imported at build time without secrets.
export const GET = (request: Request) => toNextJsHandler(auth()).GET(request);
export const POST = (request: Request) => toNextJsHandler(auth()).POST(request);
