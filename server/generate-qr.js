const qrcode = require('qrcode-terminal');
const { loadConfig } = require('./configManager');

const config = loadConfig();
const apiKey = config.security?.api_key;

if (!apiKey || apiKey === 'REPLACE_ME_WITH_A_SECRET_KEY') {
    console.error('Error: Please set a secure api_key in config.json before generating a QR code.');
    process.exit(1);
}

console.log('\nScan this QR code with the DataDonor iOS app to populate your API Key:\n');
qrcode.generate(apiKey, { small: true }, function (qr) {
    console.log(qr);
});
