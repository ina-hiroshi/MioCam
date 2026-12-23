/**
 * Firestore の文書 ID として使える値か確認する
 * @param {unknown} value 入力値
 * @return {boolean} 文書 ID として有効か
 */
export function isDocumentId(value: unknown): value is string {
  return typeof value === "string" && value.trim().length > 0 &&
    !value.includes("/") && value !== "." && value !== ".." &&
    !/^__.*__$/.test(value) && Buffer.byteLength(value) <= 1500;
}
