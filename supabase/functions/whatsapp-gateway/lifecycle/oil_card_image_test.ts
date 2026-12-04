import { assert, assertEquals } from "jsr:@std/assert@1";
import {
  chooseOilCardImage,
  oilCardImageExampleBytes,
  oilCardImageMime,
  oilCardImageTemplate,
  validOilCardImagePath,
} from "./oil_card_image.ts";
import { createWabaMessageTemplate } from "../meta_oauth.ts";

const T = "a66b5bad-953e-48d7-9aef-6bbe1f7f172d";

Deno.test("قالب الصورة: رأس صورة، معاملان، تحية محايدة، لا متغير في الطرفين", () => {
  const s = oilCardImageTemplate;
  assertEquals(s.name, "oil_card_image_ar");
  assertEquals(s.headerImage, true);
  assertEquals(s.paramKeys, ["customer", "shop"]);
  assertEquals((s.bodyText.match(/\{\{\d+\}\}/g) ?? []).length, 2);
  assertEquals(s.exampleBodyParams.length, 2);
  assert(!s.bodyText.trim().startsWith("{{"));
  assert(!s.bodyText.trim().endsWith("}}"));
  assert(!s.bodyText.includes("لغيار الزيت"));
  assert(s.bodyText.includes("الصورة"));
});

Deno.test("صورة المثال PNG حقيقية", () => {
  const b = oilCardImageExampleBytes();
  assert(b.length > 5000);
  assertEquals([...b.slice(0, 4)], [0x89, 0x50, 0x4e, 0x47]);
});

Deno.test("المسار: داخل مجلد المحل فقط وباسم بسيط", () => {
  assertEquals(validOilCardImagePath(T, `${T}/123.png`), `${T}/123.png`);
  assertEquals(validOilCardImagePath(T, `${T}/o-9_x.jpg`), `${T}/o-9_x.jpg`);
  assertEquals(validOilCardImagePath(T, `other/123.png`), null);
  assertEquals(validOilCardImagePath(T, `${T}/../x/1.png`), null);
  assertEquals(validOilCardImagePath(T, `${T}/a/1.png`), null);
  assertEquals(validOilCardImagePath(T, `${T}/1.pdf`), null);
  assertEquals(validOilCardImagePath(T, ""), null);
  assertEquals(validOilCardImagePath("", `/1.png`), null);
  assertEquals(oilCardImageMime("x/1.jpg"), "image/jpeg");
  assertEquals(oilCardImageMime("x/1.png"), "image/png");
});

function fakeDb(opts: {
  mode?: string;
  approved?: boolean;
  file?: Uint8Array | null;
}) {
  const downloads: string[] = [];
  const db = {
    downloads,
    from(table: string) {
      const chain = {
        select: () => chain,
        eq: () => chain,
        limit: () =>
          Promise.resolve({
            data: table === "tenant_whatsapp_templates" && opts.approved
              ? [{ status: "approved" }]
              : [],
          }),
        maybeSingle: () =>
          Promise.resolve({
            data: table === "wa_oil_card_settings" && opts.mode
              ? { mode: opts.mode }
              : null,
          }),
      };
      return chain;
    },
    storage: {
      from: () => ({
        download: (path: string) => {
          downloads.push(path);
          return Promise.resolve(
            opts.file
              ? { data: new Blob([opts.file as BlobPart]), error: null }
              : { data: null, error: { message: "not found" } },
          );
        },
      }),
    },
  };
  return db;
}

const png = new Uint8Array([0x89, 0x50, 0x4e, 0x47, 1, 2, 3]);
const vars = { customer: "باقر", shop: "بابل", image_path: `${T}/77.png` };

Deno.test("الصورة تُختار: وضع افتراضي (بلا صف) + قالب معتمد + ملف موجود", async () => {
  const db = fakeDb({ approved: true, file: png });
  // deno-lint-ignore no-explicit-any
  const img = await chooseOilCardImage(db as any, T, "dualhook", vars);
  assert(img);
  assertEquals(img.path, `${T}/77.png`);
  assertEquals(img.mimeType, "image/png");
  assertEquals([...img.bytes], [...png]);
});

Deno.test("وضع النص → لا صورة ولا تحميل", async () => {
  const db = fakeDb({ mode: "text", approved: true, file: png });
  // deno-lint-ignore no-explicit-any
  assertEquals(await chooseOilCardImage(db as any, T, "dualhook", vars), null);
  assertEquals(db.downloads.length, 0);
});

Deno.test("قالب الصورة غير معتمد → لا صورة (تبقى الأسطر)", async () => {
  const db = fakeDb({ approved: false, file: png });
  // deno-lint-ignore no-explicit-any
  assertEquals(await chooseOilCardImage(db as any, T, "cloud_api", vars), null);
  assertEquals(db.downloads.length, 0);
});

Deno.test("الملف غير موجود أو مسار محل آخر → لا صورة", async () => {
  const missing = fakeDb({ approved: true, file: null });
  // deno-lint-ignore no-explicit-any
  assertEquals(
    await chooseOilCardImage(missing as any, T, "dualhook", vars),
    null,
  );

  const other = fakeDb({ approved: true, file: png });
  const stolen = { ...vars, image_path: "someone-else/77.png" };
  // deno-lint-ignore no-explicit-any
  assertEquals(
    await chooseOilCardImage(other as any, T, "dualhook", stolen),
    null,
  );
  assertEquals(other.downloads.length, 0);

  // deno-lint-ignore no-explicit-any
  assertEquals(
    await chooseOilCardImage(other as any, T, "dualhook", { customer: "x" }),
    null,
  );
});

Deno.test("إنشاء القالب عند ميتا: رأس IMAGE بمعرّف المثال قبل النص", async () => {
  const realFetch = globalThis.fetch;
  let sent: Record<string, unknown> = {};
  globalThis.fetch = ((_url: string, init?: RequestInit) => {
    sent = JSON.parse(String(init?.body ?? "{}"));
    return Promise.resolve(
      new Response(JSON.stringify({ id: "991", status: "PENDING" }), {
        status: 200,
      }),
    );
  }) as typeof fetch;
  try {
    const r = await createWabaMessageTemplate({
      wabaId: "w1",
      accessToken: "t",
      templateName: oilCardImageTemplate.name,
      language: "ar",
      category: "utility",
      bodyText: oilCardImageTemplate.bodyText,
      exampleBodyParams: oilCardImageTemplate.exampleBodyParams,
      headerImageHandle: "4::handle",
    });
    assertEquals(r.ok, true);
    assertEquals(r.templateId, "991");
    const comps = sent.components as Array<Record<string, unknown>>;
    assertEquals(comps.length, 2);
    assertEquals(comps[0].type, "HEADER");
    assertEquals(comps[0].format, "IMAGE");
    assertEquals(comps[0].example, { header_handle: ["4::handle"] });
    assertEquals(comps[1].type, "BODY");
  } finally {
    globalThis.fetch = realFetch;
  }
});
