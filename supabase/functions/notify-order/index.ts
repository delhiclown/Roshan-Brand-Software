type OrderRecord = {
  id: string | number;
  user_id: string | null;
  product_name: string;
  product_type: string;
  price: string | number;
};

function isObject(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null;
}

function isOrderRecord(value: unknown): value is OrderRecord {
  if (!isObject(value)) return false;

  const price = value.price;
  return (
    (typeof value.id === "string" || typeof value.id === "number") &&
    (typeof value.user_id === "string" || value.user_id === null) &&
    typeof value.product_name === "string" &&
    typeof value.product_type === "string" &&
    (typeof price === "string" || typeof price === "number") &&
    String(value.id).length > 0 &&
    (value.user_id === null || value.user_id.length > 0) &&
    value.product_name.length > 0 &&
    value.product_type.length > 0 &&
    String(price).trim().length > 0 &&
    Number.isFinite(Number(price))
  );
}

function response(body: Record<string, unknown>, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json" },
  });
}

Deno.serve(async (request: Request): Promise<Response> => {
  if (request.method !== "POST") {
    return response({ ok: false, error: "Method not allowed" }, 405);
  }

  try {
    const payload: unknown = await request.json();
    if (!isObject(payload)) {
      return response({ ok: false, error: "Invalid webhook payload" }, 400);
    }

    if (payload.type !== "INSERT") {
      return response({ ok: true, ignored: true });
    }

    if (!isOrderRecord(payload.record)) {
      return response({ ok: false, error: "Invalid order record" }, 400);
    }

    const botToken = Deno.env.get("TELEGRAM_BOT_TOKEN");
    const chatId = Deno.env.get("TELEGRAM_CHAT_ID");
    if (!botToken || !chatId) {
      console.error("Missing TELEGRAM_BOT_TOKEN or TELEGRAM_CHAT_ID secret");
      return response({ ok: false, error: "Telegram configuration is missing" }, 500);
    }

    const order = payload.record;
    const price = new Intl.NumberFormat("en-IN", {
      style: "currency",
      currency: "INR",
      maximumFractionDigits: 2,
    }).format(Number(order.price));
    const message = [
      "New order arrived on TatkalX",
      `Order ID: ${order.id}`,
      `Product name: ${order.product_name}`,
      `Product type: ${order.product_type}`,
      `Price: ${price}`,
      `User ID: ${order.user_id ?? "Not linked"}`,
      "Open the admin panel and deliver the order.",
    ].join("\n");

    const telegramResponse = await fetch(
      `https://api.telegram.org/bot${botToken}/sendMessage`,
      {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ chat_id: chatId, text: message }),
      },
    );

    if (!telegramResponse.ok) {
      const details = await telegramResponse.text();
      console.error("Telegram sendMessage failed", {
        status: telegramResponse.status,
        details,
      });
      return response({ ok: false, error: "Telegram rejected the message" }, 502);
    }

    return response({ ok: true, message: "Order notification sent" });
  } catch (error) {
    console.error("notify-order failed", error);
    return response({ ok: false, error: "Failed to process order notification" }, 500);
  }
});
