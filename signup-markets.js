// Direct account creation can open one market at a time. A public country listing
// remains available even when an older backend cannot report a market's status.
window.signupMarketFields = function (client) {
  return {
    publicCountries: [],
    marketCatalogError: false,

    async loadPublicCountries() {
      this.marketCatalogError = false;
      const { data, error } = await client.rpc('signup_markets');
      if (!error && Array.isArray(data)) {
        this.publicCountries = data;
        return;
      }
      this.marketCatalogError = true;
      const fallback = await client.from('countries').select('id, name, code, currency_code')
        .is('archived_at', null).order('name', { ascending: true });
      this.publicCountries = fallback.data || [];
    },

    selectedSignupMarket() {
      return this.publicCountries.find(country => country.id === this.form.countryId);
    },

    countrySelectionUnavailable() {
      return Boolean(this.form.countryId) && this.selectedSignupMarket()?.signup_enabled !== true;
    },

    countryEnquiryUrl() {
      const query = new URLSearchParams({ request: 'availability' });
      const country = this.selectedSignupMarket();
      if (country) query.set('country', country.name);
      return 'contact.html?' + query.toString() + '#contactForm';
    },

    async confirmSignupMarket() {
      const selected = this.selectedSignupMarket();
      if (!selected || selected.signup_enabled !== true) {
        this.authError = 'Choose a country where self-service registration is available.';
        return false;
      }
      try {
        const { data, error } = await client.rpc('signup_market_enabled', {p_country_id: selected.id});
        if (error || typeof data !== 'boolean') throw new Error('Market status unavailable');
        if (data === false) {
          selected.signup_enabled = false;
          this.authError = 'Self-service signup is unavailable in this country.';
          return false;
        }
        if (selected.id !== this.form.countryId) {
          this.authError = 'Your country selection changed. Review it and try again.';
          return false;
        }
        return true;
      } catch {
        this.authError = 'We could not verify signup availability. Please try again.';
        return false;
      }
    }
  };
};
