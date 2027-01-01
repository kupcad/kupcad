// The kupcad the integration tests run: the core's build, `zig build`, or the one KUPCAD names.

import { fileURLToPath } from 'node:url';

export const KUPCAD =
  process.env.KUPCAD ?? fileURLToPath(new URL('../../../core/zig-out/bin/kupcad', import.meta.url));
