/** The CPU time `fn` takes, in ms. A limit on the clock also counts whatever else a busy machine is doing, and fails now and then. */
export async function cpuMs(fn) {
  const before = process.cpuUsage();
  await fn();
  const { user, system } = process.cpuUsage(before);
  return Math.round((user + system) / 1000);
}
