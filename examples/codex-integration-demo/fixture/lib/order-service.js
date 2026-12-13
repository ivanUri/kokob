const crypto = require("node:crypto");

const ordersByKey = new Map();

function validateCreateOrderInput(input) {
  if (!input || typeof input !== "object") throw new TypeError("createOrder input must be an object");
  if (typeof input.customerId !== "string" || input.customerId.trim() === "") throw new TypeError("customerId must be a non-empty string");
  if (!Array.isArray(input.items) || input.items.length === 0) throw new TypeError("items must be a non-empty array");
  for (const item of input.items) {
    if (!item || typeof item.sku !== "string" || item.sku.trim() === "") throw new TypeError("every item must have a non-empty sku");
    if (!Number.isInteger(item.quantity) || item.quantity <= 0) throw new TypeError("every item quantity must be a positive integer");
  }
  if (!Number.isInteger(input.totalCents) || input.totalCents < 0) throw new TypeError("totalCents must be a non-negative integer");
}

function requestFingerprint(input) { return crypto.createHash("sha256").update(JSON.stringify(input)).digest("hex"); }

function createOrder(input) {
  validateCreateOrderInput(input);
  const fingerprint = requestFingerprint(input);
  const previous = ordersByKey.get(input.idempotencyKey);
  if (previous) {
    if (previous.fingerprint !== fingerprint) throw new Error("idempotency key was reused with a different request");
    return previous.order;
  }
  const order = { id: `ord_${ordersByKey.size + 1}`, customerId: input.customerId, items: input.items, totalCents: input.totalCents };
  ordersByKey.set(input.idempotencyKey, { fingerprint, order });
  return order;
}

function resetOrdersForTest() { ordersByKey.clear(); }

module.exports = { createOrder, resetOrdersForTest };
