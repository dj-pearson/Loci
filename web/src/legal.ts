/**
 * Facts about the business that the privacy policy and the terms state. Only the owner
 * knows them, so they start empty. Fill in every one before the site goes live:
 * scripts/check-legal.mjs stops a production build (CF_PAGES=1 or NODE_ENV=production)
 * while any is empty, and only warns for a local build.
 *
 * Plain text, no HTML. They are public: they appear on /privacy/ and /terms/.
 */
export const LEGAL = {
  /** The company that publishes Lociate, exactly as registered, such as "Example Media LLC". */
  entityName: '',
  /** Its postal address on one line, for legal notices and data-protection requests. */
  postalAddress: '',
  /** The US state whose law governs the terms, such as "Ohio". */
  governingState: '',
  /** Where the Contabo server with accounts and synced notes runs, such as "Germany" or "the United States". */
  serverCountry: '',
  /** The company that sends confirmation and password-reset emails, such as "Amazon SES" or "Resend". */
  emailProvider: '',
};

export type LegalFact = keyof typeof LEGAL;

/** The names of the facts that are still empty. */
export function missingLegalFacts(facts: Record<string, string> = LEGAL): string[] {
  return Object.entries(facts)
    .filter(([, value]) => value.trim() === '')
    .map(([name]) => name);
}
