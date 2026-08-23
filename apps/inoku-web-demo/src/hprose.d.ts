declare module "hprose-html5" {
  const hprose: {
    Client: {
      create(url: string, functions: string[]): Record<string, (...args: unknown[]) => Promise<unknown>> & { timeout?: number };
    };
  };
  export default hprose;
}
