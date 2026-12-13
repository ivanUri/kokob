const test = require("node:test");
const assert = require("node:assert/strict");
const { createOrder, resetOrdersForTest } = require("../lib/order-service");

test.beforeEach(() => resetOrdersForTest());

test("creates an order for a valid request", () => {
  const order = createOrder({ idempotencyKey: "checkout-1", customerId: "customer-42", items: [{ sku: "sku-red", quantity: 2 }], totalCents: 2598 });
  assert.equal(order.id, "ord_1");
  assert.equal(order.totalCents, 2598);
});

test("rejects invalid input", () => {
  assert.throws(() => createOrder({ idempotencyKey: "invalid", customerId: "", items: [], totalCents: -1 }), TypeError);
});

test("replays exactly and rejects a conflicting idempotency request", () => {
  const request = { idempotencyKey: "checkout-2", customerId: "customer-42", items: [{ sku: "sku-red", quantity: 1 }], totalCents: 1299 };
  const first = createOrder(request);
  assert.strictEqual(createOrder({ ...request, items: [{ ...request.items[0] }] }), first);
  assert.throws(() => createOrder({ ...request, totalCents: 1300 }), /different request/);
});
