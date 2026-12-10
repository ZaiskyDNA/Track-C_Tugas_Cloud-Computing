// Contoh. File config.js asli dibuat otomatis oleh scripts/deploy.sh dari output stack
// dan tidak di-commit. Nilai ini bukan rahasia (ID publik), tetapi berbeda di setiap deploy.
window.APP_CONFIG = {
  region: "ap-southeast-1",
  apiUrl: "https://xxxxxxxxxx.execute-api.ap-southeast-1.amazonaws.com",
  userPoolId: "ap-southeast-1_XXXXXXXXX",
  userPoolClientId: "xxxxxxxxxxxxxxxxxxxxxxxxxx",
};
