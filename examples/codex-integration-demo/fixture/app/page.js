"use client";

import { useMemo, useState } from "react";

const orders = [
  { id: "ORD-1042", customer: "Linh Nguyen", total: "$128.40", status: "Paid", age: "2 min ago" },
  { id: "ORD-1041", customer: "Marcus Chen", total: "$74.00", status: "Processing", age: "11 min ago" },
  { id: "ORD-1040", customer: "Aisha Patel", total: "$312.90", status: "Shipped", age: "24 min ago" },
  { id: "ORD-1039", customer: "Noah Williams", total: "$46.20", status: "Needs review", age: "38 min ago" },
];

const statusTone = { Paid: "good", Processing: "active", Shipped: "good", "Needs review": "warning" };

export default function Home() {
  const [status, setStatus] = useState("All");
  const filteredOrders = useMemo(
    () => status === "All" ? orders : orders.filter((order) => order.status === status),
    [status],
  );

  return (
    <main className="shell">
      <section className="hero">
        <div>
          <p className="eyebrow">KOKOB / OPERATIONS</p>
          <h1>Order control center</h1>
          <p className="subtitle">A calm view of today&apos;s revenue, fulfillment, and exceptions.</p>
        </div>
        <div className="health"><span /> All systems healthy</div>
      </section>

      <section className="stats" aria-label="Order summary">
        <article><span>Today&apos;s revenue</span><strong>$18,492.80</strong><small className="positive">+12.4% vs yesterday</small></article>
        <article><span>Orders</span><strong>184</strong><small>26 awaiting fulfillment</small></article>
        <article><span>Average order</span><strong>$100.50</strong><small>+3.1% this week</small></article>
      </section>

      <section className="orders-card" aria-labelledby="recent-orders">
        <div className="card-heading">
          <div><p className="eyebrow">LIVE QUEUE</p><h2 id="recent-orders">Recent orders</h2></div>
          <label className="filter">Filter by status
            <select aria-label="Filter orders by status" value={status} onChange={(event) => setStatus(event.target.value)}>
              <option>All</option><option>Paid</option><option>Processing</option><option>Shipped</option><option>Needs review</option>
            </select>
          </label>
        </div>
        <div className="order-list">
          {filteredOrders.length === 0 ? <p className="empty">No orders match this status.</p> : filteredOrders.map((order) => (
            <div className="order-row" key={order.id}>
              <div className="order-icon">{order.id.slice(-2)}</div>
              <div className="order-main"><strong>{order.id}</strong><span>{order.customer}</span></div>
              <span className={`badge ${statusTone[order.status]}`}>{order.status}</span>
              <div className="order-total"><strong>{order.total}</strong><span>{order.age}</span></div>
            </div>
          ))}
        </div>
      </section>
    </main>
  );
}
