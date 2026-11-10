const { ethers } = require('./lib/eth');

// node -e 'require("./create-account").trustAnchorCreateAccount()'
module.exports.trustAnchorCreateAccount = function () {
    trustAnchorCreateAccount();
};

function trustAnchorCreateAccount() {
    const wallet = ethers.Wallet.createRandom();
    // Same shape web3.eth.accounts.create() printed. Strip the 0x when pasting
    // the key into TRUST_ANCHOR_PK (see ta-node-env).
    console.log('%j', { address: wallet.address, privateKey: wallet.privateKey });
}
