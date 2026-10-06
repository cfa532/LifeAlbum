declare module "hprose-html5" {
  const hprose: {
    Client: {
      create(url: string, functions: string[]): Record<string, (...args: unknown[]) => Promise<unknown>> & { timeout?: number; afterFilter: { use(handler: (request: Uint8Array, context: { timeout: number }) => Promise<Uint8Array>): void } };
    };
  };
  export default hprose;
}
