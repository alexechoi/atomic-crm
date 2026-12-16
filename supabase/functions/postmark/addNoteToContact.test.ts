// @vitest-environment node
import { describe, it, expect, vi, beforeEach } from "vitest";
import { addNoteToContact, findActiveSaleByEmail } from "./addNoteToContact";
import { emailContactInfo } from "../_shared/emailContacts.ts";

const mockFrom = vi.hoisted(() => vi.fn());
const mockRpc = vi.hoisted(() => vi.fn());

vi.mock("../_shared/supabaseAdmin.ts", () => ({
  supabaseAdmin: {
    from: (...args: unknown[]) => mockFrom(...args),
    rpc: (...args: unknown[]) => mockRpc(...args),
  },
}));

const secondaryLookupResult = (
  rows: unknown[],
  error: { message: string } | null = null,
) => ({
  neq: () => ({
    order: () => ({
      limit: () => Promise.resolve({ data: error ? null : rows, error }),
    }),
  }),
});

const primaryLookupMiss = {
  select: () => ({
    eq: () => ({
      neq: () => ({
        maybeSingle: () => Promise.resolve({ data: null, error: null }),
      }),
    }),
  }),
};

describe("addNoteToContact", () => {
  beforeEach(() => {
    vi.clearAllMocks();
  });
  afterAll(() => {
    vi.resetAllMocks();
  });
  describe("findActiveSaleByEmail", () => {
    it("returns the active sale whose primary email matches the sender", async () => {
      const salesRecord = { id: 1, email: "sales@company.com" };
      mockFrom.mockReturnValueOnce({
        select: () => ({
          eq: () => ({
            neq: () => ({
              maybeSingle: () =>
                Promise.resolve({ data: salesRecord, error: null }),
            }),
          }),
        }),
      });

      const result = await findActiveSaleByEmail("sales@company.com");

      expect(result.data).toEqual(salesRecord);
      expect(mockFrom).toHaveBeenCalledTimes(1);
    });

    it("looks up the secondary emails when no primary email matches", async () => {
      const salesRecord = {
        id: 1,
        email: "sales@company.com",
        secondary_emails: ["perso@gmail.com"],
      };
      const contains = vi
        .fn()
        .mockReturnValue(secondaryLookupResult([salesRecord]));

      mockFrom
        .mockReturnValueOnce({
          select: () => ({
            eq: () => ({
              neq: () => ({
                maybeSingle: () => Promise.resolve({ data: null, error: null }),
              }),
            }),
          }),
        })
        .mockReturnValueOnce({ select: () => ({ contains }) });

      const result = await findActiveSaleByEmail("perso@gmail.com");

      expect(result.data).toEqual(salesRecord);
      expect(contains).toHaveBeenCalledWith(
        "secondary_emails",
        '["perso@gmail.com"]',
      );
    });

    it("attributes to nobody when two sales share the same secondary email", async () => {
      const consoleSpy = vi
        .spyOn(console, "error")
        .mockImplementation(() => {});

      mockFrom.mockReturnValueOnce(primaryLookupMiss).mockReturnValueOnce({
        select: () => ({
          contains: () =>
            secondaryLookupResult([
              { id: 3, email: "a@company.com" },
              { id: 9, email: "b@company.com" },
            ]),
        }),
      });

      const result = await findActiveSaleByEmail("shared@x.com");

      expect(result.data).toBe(null);
      expect(result.error).toBe(null);

      consoleSpy.mockRestore();
    });

    it("names both sales in the logs when it refuses an ambiguous sender", async () => {
      const consoleSpy = vi
        .spyOn(console, "error")
        .mockImplementation(() => {});

      mockFrom.mockReturnValueOnce(primaryLookupMiss).mockReturnValueOnce({
        select: () => ({
          contains: () =>
            secondaryLookupResult([
              { id: 3, email: "a@company.com" },
              { id: 9, email: "b@company.com" },
            ]),
        }),
      });

      await findActiveSaleByEmail("shared@x.com");

      expect(consoleSpy).toHaveBeenCalledWith(
        expect.stringContaining("shared@x.com"),
      );
      expect(consoleSpy).toHaveBeenCalledWith(expect.stringContaining("3, 9"));

      consoleSpy.mockRestore();
    });

    it("surfaces a failure of the secondary lookup instead of reporting no sale", async () => {
      mockFrom.mockReturnValueOnce(primaryLookupMiss).mockReturnValueOnce({
        select: () => ({
          contains: () => secondaryLookupResult([], { message: "DB error" }),
        }),
      });

      const result = await findActiveSaleByEmail("perso@gmail.com");

      expect(result.data).toBe(null);
      expect(result.error).toEqual({ message: "DB error" });
    });

    it("returns no sale rather than an error when nothing matches", async () => {
      mockFrom
        .mockReturnValueOnce({
          select: () => ({
            eq: () => ({
              neq: () => ({
                maybeSingle: () => Promise.resolve({ data: null, error: null }),
              }),
            }),
          }),
        })
        .mockReturnValueOnce({
          select: () => ({ contains: () => secondaryLookupResult([]) }),
        });

      const result = await findActiveSaleByEmail("nobody@x.com");

      expect(result.data).toBe(null);
      expect(result.error).toBe(null);
    });

    it("lowercases the sender, since the jsonb lookup is case sensitive unlike the citext column", async () => {
      const salesRecord = {
        id: 1,
        email: "sales@company.com",
        secondary_emails: ["perso@gmail.com"],
      };
      const eq = vi.fn().mockReturnValue({
        neq: () => ({
          maybeSingle: () => Promise.resolve({ data: null, error: null }),
        }),
      });
      const contains = vi
        .fn()
        .mockReturnValue(secondaryLookupResult([salesRecord]));

      mockFrom
        .mockReturnValueOnce({ select: () => ({ eq }) })
        .mockReturnValueOnce({ select: () => ({ contains }) });

      const result = await findActiveSaleByEmail("  Perso@Gmail.COM  ");

      expect(eq).toHaveBeenCalledWith("email", "perso@gmail.com");
      expect(contains).toHaveBeenCalledWith(
        "secondary_emails",
        '["perso@gmail.com"]',
      );
      expect(result.data).toEqual(salesRecord);
    });

    it("does not look up the secondary emails when the first query fails", async () => {
      mockFrom.mockReturnValueOnce({
        select: () => ({
          eq: () => ({
            neq: () => ({
              maybeSingle: () =>
                Promise.resolve({ data: null, error: { message: "DB error" } }),
            }),
          }),
        }),
      });

      const result = await findActiveSaleByEmail("sales@company.com");

      expect(result.error).toEqual({ message: "DB error" });
      expect(mockFrom).toHaveBeenCalledTimes(1);
    });
  });

  describe("addNoteToContact", () => {
    const sales = { id: 1 };
    const baseParams = {
      sales,
      salesEmail: "sales@company.com",
      email: "alice@acme.com",
      domain: "acme.com",
      firstName: "Alice",
      lastName: "Smith",
      noteContent: "A note",
      attachments: [],
      companyName: "Acme",
      website: "https://acme.com",
    };

    it("omits company creation details for a generic mailbox", () => {
      expect(
        emailContactInfo({
          ...baseParams,
          email: "alice@gmail.com",
          domain: "gmail.com",
        }).company_name,
      ).toBeNull();
    });

    it("files the note under the supplied sale and refreshes the contact", async () => {
      const attachments = [
        {
          title: "test",
          type: "text/plain",
          path: "test",
          src: "https://example.com/test",
        },
      ];
      const updateContact = vi.fn().mockResolvedValue({ error: null });
      mockRpc
        .mockResolvedValueOnce({ data: 10, error: null })
        .mockResolvedValueOnce({ data: 20, error: null });
      mockFrom.mockReturnValueOnce({ update: () => ({ eq: updateContact }) });

      const result = await addNoteToContact({ ...baseParams, attachments });

      expect(result).toBeUndefined();
      expect(mockRpc).toHaveBeenNthCalledWith(
        1,
        "get_or_create_contact_from_email_info",
        {
          p_contact: {
            first_name: "Alice",
            last_name: "Smith",
            email: "alice@acme.com",
            domain: "acme.com",
            company_name: "Acme",
            website: "https://acme.com",
          },
          p_sales_id: 1,
        },
      );
      expect(mockRpc).toHaveBeenNthCalledWith(2, "insert_email_contact_note", {
        p_contact_id: 10,
        p_sales_id: 1,
        p_text: "A note",
        p_attachments: attachments,
      });
      expect(mockFrom).toHaveBeenCalledExactlyOnceWith("contacts");
      expect(updateContact).toHaveBeenCalledExactlyOnceWith("id", 10);
    });

    it("returns 500 when inserting the note fails", async () => {
      mockRpc
        .mockResolvedValueOnce({ data: 10, error: null })
        .mockResolvedValueOnce({ error: { message: "Insert failed" } });

      const response = await addNoteToContact(baseParams);

      expect(response?.status).toBe(500);
      expect(await response?.text()).toBe(
        "Could not add note to contact alice@acme.com, sales sales@company.com",
      );
      expect(mockFrom).not.toHaveBeenCalled();
    });

    it("returns 500 when resolving the contact fails", async () => {
      const consoleSpy = vi
        .spyOn(console, "error")
        .mockImplementation(() => {});
      mockRpc.mockResolvedValueOnce({
        data: null,
        error: { message: "DB error" },
      });

      try {
        const response = await addNoteToContact(baseParams);

        expect(response?.status).toBe(500);
        expect(await response?.text()).toBe(
          "Could not get or create contact from database, email: alice@acme.com, sales: sales@company.com",
        );
        expect(consoleSpy).toHaveBeenCalled();
        expect(mockRpc).toHaveBeenCalledTimes(1);
      } finally {
        consoleSpy.mockRestore();
      }
    });
  });
});
