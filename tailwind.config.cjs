module.exports = {
  content: ['./*.html', './i18n.js', './pwa-register.js', './monthly-billing.js', './session-security.js', './private-downloads.js'],
  theme: {
    extend: {
      colors: {
        ink: '#0f172a',
        muted: '#64748b',
        brand: '#00806b',
        brandDark: '#075e56',
        mushavo: {
          50: '#ecfdf5',
          100: '#dcfce7',
          500: '#10b981',
          600: '#059669',
          700: '#047857'
        }
      },
      boxShadow: {
        glass: '0 24px 80px rgba(15, 23, 42, 0.12)',
        soft: '0 1px 3px rgba(0,0,0,0.08)',
        signup: '0 18px 70px rgba(15,23,42,0.12)'
      }
    }
  }
};
