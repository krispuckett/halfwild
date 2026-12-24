// The calls pair.ts and the guide make to qrcode, which ships without its own types.
declare module "qrcode" {
  const QRCode: {
    create(text: string, options?: { errorCorrectionLevel?: "L" | "M" | "Q" | "H" }): { modules: { size: number; data: Uint8Array } };
    toString(text: string, options?: { type?: "terminal" | "svg" | "utf8"; small?: boolean }): Promise<string>;
    toFile(path: string, text: string, options?: { width?: number; margin?: number }): Promise<void>;
  };
  export default QRCode;
}
