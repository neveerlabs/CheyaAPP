import { createError } from "nitro/h3";
import { getServerEnvironmentVariable } from "./server-supabase";

const WINDOW_MS = 15 * 60 * 1000;
const MAX_ATTEMPTS = 5;
const attemptsByAddress = new Map<string, { count: number; resetAt: number }>();

function isMatchingCode(candidate: string, expected: string): boolean {
  if (candidate.length !== expected.length) return false;
  let difference = 0;
  for (let index = 0; index < expected.length; index += 1) {
    difference |= candidate.charCodeAt(index) ^ expected.charCodeAt(index);
  }
  return difference === 0;
}

export function verifyAccessCode(candidate: unknown, address: string): void {
  const expectedCode = getServerEnvironmentVariable("APP_ACCESS_CODE");
  if (!expectedCode || !/^\d{6}$/.test(expectedCode)) {
    throw createError({
      statusCode: 503,
      statusMessage: "Sign-in access code is not configured correctly on the server.",
    });
  }
  if (typeof candidate !== "string" || !/^\d{6}$/.test(candidate)) {
    throw createError({
      statusCode: 400,
      statusMessage: "Enter the complete six-digit access code.",
    });
  }

  const now = Date.now();
  const attempt = attemptsByAddress.get(address);
  if (attempt && attempt.resetAt <= now) attemptsByAddress.delete(address);
  const currentAttempt = attemptsByAddress.get(address);
  if (currentAttempt && currentAttempt.count >= MAX_ATTEMPTS) {
    throw createError({
      statusCode: 429,
      statusMessage: "Too many incorrect access-code attempts. Try again in 15 minutes.",
    });
  }

  if (!isMatchingCode(candidate, expectedCode)) {
    attemptsByAddress.set(address, {
      count: (currentAttempt?.count ?? 0) + 1,
      resetAt: currentAttempt?.resetAt ?? now + WINDOW_MS,
    });
    throw createError({
      statusCode: 401,
      statusMessage: "Incorrect access code.",
    });
  }

  attemptsByAddress.delete(address);
}
