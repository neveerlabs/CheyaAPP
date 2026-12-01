import { defineEventHandler, getHeader, readBody } from "nitro/h3";
import { verifyAccessCode } from "../src/lib/access-code";

export default defineEventHandler(async (event) => {
  const body: unknown = await readBody(event);
  const candidate =
    typeof body === "object" && body !== null && "code" in body
      ? body.code
      : null;
  const forwardedAddress = getHeader(event, "x-vercel-forwarded-for");
  const address =
    forwardedAddress?.split(",")[0].trim() ??
    event.node?.req.socket.remoteAddress ??
    "unknown";

  verifyAccessCode(candidate, address);
  return { verified: true };
});
