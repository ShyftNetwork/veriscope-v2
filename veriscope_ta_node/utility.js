const { ethers, normalizePrivateKey, privateKeyForAddress, makeProvider, toJsonSafe, hexToAscii, asciiToHex, bytesToHex } = require('./lib/eth');
const pako = require('pako');
const axios = require('axios');
const winston = require('winston');
const dotenv = require('dotenv');
const _ = require('underscore');
dotenv.config();
const Keyv = require('keyv');
const keyv = new Keyv(process.env.REDIS_URI);


const testNetHttpUrl = process.env.HTTP;
const testNetWsUrl = process.env.WS;
const webhookUrl = process.env.WEBHOOK;
const httpPort = process.env.HTTP_API_PORT;
const webhookClientSecret = process.env.WEBHOOK_CLIENT_SECRET;

const versionCodeLength = 4;
const coinTypeLength = 32;
const coinAddressHexLengthLength = 2;

let provider = makeProvider(process.env.HTTP);
let trustAnchorWallet = new ethers.Wallet(normalizePrivateKey(((process.env.TRUST_ANCHOR_PK).split(','))[0]), provider);
let trustAnchorAccount = ((process.env.TRUST_ANCHOR_ACCOUNT).split(','))[0];

// ABI shape of the on-chain DocumentsMatrixStruct (unchanged from the web3 version)
const abiCoder = ethers.AbiCoder.defaultAbiCoder();
const DOCUMENTS_MATRIX_TYPE = 'tuple(uint256 bitsMatrix, uint16 versionCode, bytes encryptedData)';

function attachedContract(addr, fn) {
  artifact = require(process.env.CONTRACTS+fn);
  return new ethers.Contract(addr, artifact.abi, trustAnchorWallet);
}

let TrustAnchorManager = attachedContract(process.env.TRUST_ANCHOR_MANAGER_CONTRACT_ADDRESS, 'TrustAnchorManager.json');

let TrustAnchorStorage = attachedContract(process.env.TRUST_ANCHOR_STORAGE_CONTRACT_ADDRESS, 'TrustAnchorStorage.json');

let TrustAnchorExtraData_Unique = attachedContract(process.env.TRUST_ANCHOR_EXTRA_DATA_UNIQUE_CONTRACT_ADDRESS, 'TrustAnchorExtraData_Unique.json');

let TrustAnchorExtraData_Generic = attachedContract(process.env.TRUST_ANCHOR_EXTRA_DATA_GENERIC_CONTRACT_ADDRESS, 'TrustAnchorExtraData_Generic.json');

const logger = winston.createLogger({
  level: (process.env.LOG_LEVEL || 'info'),
  format: winston.format.json(),
  maxsize: 512000000,
  maxFiles: 3,
  tailable: true,
  defaultMeta: { service: 'utility' },
  transports: [
    //
    // - Write all logs with level `error` and below to `error.log`
    // - Write all logs with level `info` and below to `combined.log`
    //
    new winston.transports.File({ filename: 'logs/http-api.error.log', level: 'error' }),
    new winston.transports.File({ filename: 'logs/http-api.combined.log' }),
  ],
});

//
// If we're not in production then log to the `console` with the format:
// `${info.level}: ${info.message} JSON.stringify({ ...rest }) `
//

logger.add(new winston.transports.Console({
    format: winston.format.simple(),
}));

// Build the 256-bit document matrix bitmask from a bit string (MSB first)
function bitStringToBigInt(bits) {
    return BigInt('0b' + bits);
}

module.exports =   {
    decodeDocument: function (_documentEncoded) {

      const hex = Uint8Array.from(Buffer.from(_documentEncoded, 'hex'));
      try {

          let inflated = pako.inflate(hex);

          let inflatedToHex = Buffer.from(inflated).toString('hex');

          let unzippedEncodedDocumentsMatrix = "0x" + inflatedToHex;

          const [decoded] = abiCoder.decode([DOCUMENTS_MATRIX_TYPE], unzippedEncodedDocumentsMatrix);

          // Same shape web3's decodeParameter produced: uints as decimal strings, bytes as hex
          return {
              bitsMatrix: decoded.bitsMatrix.toString(),
              versionCode: Number(decoded.versionCode),
              encryptedData: decoded.encryptedData
          };

      } catch (err) {
          logger.error(err);
          return null;
      }

    },
    decodeDocumentMatrixInPlace: function (_dataTemplate) {

      if (_dataTemplate.versionCode == 2 || _dataTemplate.versionCode == 3) {

          let bytesDocumentMatrixEncodedPacked = ethers.toUtf8String(_dataTemplate.encryptedData);

          let encodedDocumentMatrixDataPacked = JSON.parse(bytesDocumentMatrixEncodedPacked);

          return encodedDocumentMatrixDataPacked;

      } else {
          return null;
      }

    },
    contractInterface: function(contract) {
      return new ethers.Interface(contract.abi);
    },
    unpackCryptoAddress: function (decodeDocumentMatrix) {
      // v2 documents store JSON.stringify(Buffer) => {"type":"Buffer","data":[...]}
      return ethers.toUtf8String(Uint8Array.from(decodeDocumentMatrix.data));
    },
    unpackDocumentsMatrixEncrypted: function(documentMatrix) {

      let decodedDocument = this.decodeDocument(documentMatrix);

      let decodeDocumentMatrix = this.decodeDocumentMatrixInPlace(decodedDocument);

      let unpackedCryptoAddress = this.unpackCryptoAddress(decodeDocumentMatrix);

      return unpackedCryptoAddress;
    },
    packDocumentsMatrixEncrypted: function (address) {

        let addressBuffer = Buffer.from(address);

        let travelRuleTemplate = this.createTravelRuleTemplate(addressBuffer);

        let encodedDocumentMatrix = this.encodeDocumentMatrixInPlace(travelRuleTemplate);

        let encodedDocument = this.encodeDocument(encodedDocumentMatrix.bitsMatrix, encodedDocumentMatrix.versionCode, encodedDocumentMatrix.encryptedData);

        return encodedDocument;
    },
    convertComponentsFromHex: function (hex) {
        return hexToAscii(hex);
    },
    // Returns a hex string. The web3 version returned a number[]; ethers v6
    // only accepts hex strings or Uint8Array for bytes parameters, and a hex
    // string also survives the JSON round trip through the Redis job queue.
    convertToByte32: function (string) {
        return asciiToHex(string);
    },
    convertFromByte32: function (string) {
      return hexToAscii(bytesToHex(string));
    },
    createTravelRuleTemplate: function (_documentMatrixDataBytes) {

        let documentsMatrixBitString = "";

        let documentsMatrixBits = new Array(256);

        documentsMatrixBitString += "1";
        let i = 0;
        for (i = 1 ; i < 255; i++) {
            documentsMatrixBitString += "0";
        }
        documentsMatrixBitString += "0";

        let documentMatrixBignum = bitStringToBigInt(documentsMatrixBitString);

        let versionCode = 2;

        return {"bitsMatrix" : documentMatrixBignum, "versionCode" : versionCode, "documentMatrixDataBytes" : _documentMatrixDataBytes};
    },
    formatAndPadVersionCodeTo64Bits: function (_versionCode) {

        return ethers.zeroPadValue(ethers.toBeHex(_versionCode), versionCodeLength);
    },
    formatGenericAddressToBytes: function (_coinAddress) {
        let output = 0x0;
        let outputLength = 0;

        if (ethers.isHexString(_coinAddress)) {
            let addressBigNumberHex = ethers.hexlify(_coinAddress);
            let coinAddressHexLength = ethers.dataLength(addressBigNumberHex);

            output = addressBigNumberHex;

            outputLength = ethers.zeroPadValue(ethers.toBeHex(coinAddressHexLength), 2);

        } else {

            let addressStringToHex = ethers.hexlify(ethers.toUtf8Bytes(_coinAddress));
            let coinAddressHexLength = ethers.dataLength(addressStringToHex);

            output = addressStringToHex;

            outputLength = ethers.zeroPadValue(ethers.toBeHex(coinAddressHexLength), 2);
        }

        return {"bytesLength": outputLength, "bytesOutput": output};
    },
    formatAndPadCoinTypeTo256Bits: function (_coinType) {

        let coinTypeBigNumberHex = ethers.encodeBytes32String(_coinType);

        return ethers.zeroPadValue(coinTypeBigNumberHex, 32);
    },
    createTravelRuleV3Template: function(_coinAddress, _coinType) {
        let documentsMatrixBitString = "";

        let documentsMatrixBits = new Array(256);

        documentsMatrixBitString += "0";

        //bits 0 to 253 disabled
        for (let i = 0 ; i < 254; i++) {
            documentsMatrixBitString += "0";
        }
        //254th bit set
        documentsMatrixBitString += "1";
        //255th bit not set
        documentsMatrixBitString += "0";

        let versionCode = 3;

        let versionCodePaddedAndFormatted = this.formatAndPadVersionCodeTo64Bits(versionCode);

        let outputAddressDict = this.formatGenericAddressToBytes(_coinAddress);
        let coinTypePaddedAndFormatted = this.formatAndPadCoinTypeTo256Bits(_coinType);

        let outputAddressBytesLength = outputAddressDict.bytesLength;
        let outputAddressHex = outputAddressDict.bytesOutput;

        // Keep a Uint8Array here: encodeDocumentMatrixInPlace JSON-encodes it and the
        // on-chain format is the JSON of a Uint8Array ({"0":..,"1":..}), as produced by
        // ethers v5's concat(). Must stay byte-for-byte compatible with existing attestations.
        let documentMatrixDataBytes = ethers.getBytes(ethers.concat([versionCodePaddedAndFormatted, coinTypePaddedAndFormatted, outputAddressBytesLength, outputAddressHex]));

        let documentMatrixBignum = bitStringToBigInt(documentsMatrixBitString);

        return {"bitsMatrix" : documentMatrixBignum, "versionCode" : versionCode, "documentMatrixDataBytes" : documentMatrixDataBytes};
    },
    decodeTravelRuleV3Template: function (_documentMatrixData) {

        // _documentMatrixData arrives as number[] (Object.values of the stored JSON) or bytes
        let hexlifiedData = typeof _documentMatrixData === 'string'
            ? ethers.hexlify(_documentMatrixData)
            : ethers.hexlify(Uint8Array.from(_documentMatrixData));

        let versionCode = ethers.dataSlice(hexlifiedData, 0, versionCodeLength);

        let coinType = ethers.dataSlice(hexlifiedData, versionCodeLength, versionCodeLength + coinTypeLength);

        let coinAddressHexLength = ethers.dataSlice(hexlifiedData, versionCodeLength + coinTypeLength, versionCodeLength + coinTypeLength + coinAddressHexLengthLength);

        let decodedVersionCode = Number(ethers.toBigInt(versionCode));

        let decodedCoinType = ethers.decodeBytes32String(coinType);
        let decodedCoinAddressHexLength = parseInt(coinAddressHexLength);

        let coinAddress = ethers.dataSlice(hexlifiedData, versionCodeLength + coinTypeLength + coinAddressHexLengthLength, versionCodeLength + coinTypeLength + coinAddressHexLengthLength + decodedCoinAddressHexLength);

        let baseOffset = ethers.dataLength(coinAddress) - decodedCoinAddressHexLength;

        let decodedAddress = ethers.dataSlice(coinAddress, baseOffset);

        // Decode as UTF-8 only if the bytes are valid UTF-8 (a bech32/base58 address);
        // otherwise keep the raw hex (an EVM address). ethers v5 behaved the same way
        // because any invalid byte threw and the catch below kept the hex.
        try {
            decodedAddress = ethers.toUtf8String(decodedAddress, ethers.Utf8ErrorFuncs.error);
        } catch (TypeError) {

        }

        return {"versionCode": decodedVersionCode, "coinAddress": decodedAddress, "coinType": decodedCoinType};
    },
    encodeDocumentMatrixInPlace: function (_dataTemplate) {

        if (_dataTemplate.versionCode === 2 || _dataTemplate.versionCode === 3 && _dataTemplate.documentMatrixDataBytes != null) {

            let encodedDocumentMatrixDataPacked = JSON.stringify(_dataTemplate.documentMatrixDataBytes);

            let bytesDocumentMatrixEncodedPacked = ethers.toUtf8Bytes(encodedDocumentMatrixDataPacked);

            _dataTemplate["encryptedData"] = bytesDocumentMatrixEncodedPacked;

            return _dataTemplate;
        } else {
            return null;
        }
    },
    encodeDocument: function (_bitsMatrix, _versionCode, _encryptedData) {
        if (_versionCode === 1 || _versionCode == 2 || _versionCode == 3) {
            let encodedDocumentsMatrix = abiCoder.encode(
                [DOCUMENTS_MATRIX_TYPE],
                [[ _bitsMatrix.toString(), _versionCode.toString(), _encryptedData ]]
            );

            const hex = Uint8Array.from(Buffer.from(encodedDocumentsMatrix.substr(2), 'hex'));

            let zippedEncodedDocumentsMatrix = pako.deflate(hex).buffer;

            const zippedHex = Buffer.from(zippedEncodedDocumentsMatrix).toString('hex');

            return zippedHex;
        } else {
            return null;
        }
    },
    trustAnchorGetAttestationArrayForTrustAnchorAccount: async function (account) {
        result = await TrustAnchorStorage.getAttestationKeccakArrayForTrustAnchor(account);
            logger.debug('getAttestationKeccakArrayForTrustAnchor result');
            logger.debug(result);

        var obj = {request: 'ta-get-attestation-array-for-ta-account', result: result};
        this.sendWebhookMessage(obj);
    },
    sendWebhookMessage: function (obj) {

      const instance = axios.create();

      instance.defaults.headers.common['X-WEBHOOK-TOKEN'] = webhookClientSecret;

      instance.post(webhookUrl, {
        obj: toJsonSafe(obj)
      })
      .then((res) => {
        logger.debug('sendWebsocket success');
        logger.debug(`statusCode: ${res.statusCode}`)
        logger.debug(res)
      })
      .catch((error) => {
        logger.error('sendWebsocket error');
        logger.error(error)
      });
    },
    sendWebhookMessageAsync: function (obj) {

      const instance = axios.create();

      instance.defaults.headers.common['X-WEBHOOK-TOKEN'] = webhookClientSecret;

      return  instance.post(webhookUrl, {
        obj: toJsonSafe(obj)
      });

    },

    TASign: function(message, privateKey) {

      logger.debug("TASign");
      logger.debug(message);

      // keccak256("\x19Ethereum Signed Message:\n" + len + message), as ethereumjs-util hashPersonalMessage did
      var hash = ethers.hashMessage(String(message));
      logger.debug(hash);
      var signingKey = new ethers.SigningKey(normalizePrivateKey(privateKey));
      var sig = signingKey.sign(hash);
      // ethereumjs-util ecsign(hash, key, chainId=1) returned v = recovery + chainId*2 + 35 => 37 or 38 (0x25 / 0x26)
      var v = sig.yParity + 37;
      var template = {};

      template['SignatureHash'] = hash;
      template['Signature'] = { r: sig.r, s: sig.s, v: '0x' + v.toString(16) };
      logger.debug(template);

      return template;

    },
    GetEthPublicKey: function(privateKey) {

      logger.debug("GetEthPublicKey");
      logger.debug(privateKey);

      if (Buffer.isBuffer(privateKey)) {
          privateKey = "0x" + privateKey.toString('hex');
      }

      // eth-crypto returned the uncompressed public key without the 0x04 prefix (128 hex chars)
      const uncompressed = ethers.SigningKey.computePublicKey(normalizePrivateKey(privateKey), false);
      return uncompressed.slice(4);

    },
    taGetAttestationComponents: async function (attestation_hash) {

        result = await TrustAnchorStorage.getAttestationComponents(attestation_hash);
        logger.debug('getAttestationComponents result');
        logger.debug(result);

        var documentsMatrixEncrypted = this.convertComponentsFromHex(result['documentsMatrixEncrypted']);
        logger.debug('documentsMatrixEncrypted');
        logger.debug(documentsMatrixEncrypted);

        var decodedDocument = this.decodeDocument(documentsMatrixEncrypted);
        logger.debug('decodedDocument');
        logger.debug(decodedDocument);

        if (!decodedDocument) {
            logger.warn('Failed to decode document for attestation: ' + attestation_hash);
            return null;
        }

        var versionCode = decodedDocument.versionCode;
        logger.debug('versionCode');
        logger.debug(versionCode);

        if (versionCode == 3) {
            var encryptedData = decodedDocument.encryptedData;
            logger.debug('encryptedData');
            logger.debug(encryptedData);

            var decodedDocumentMatrixInPlace = this.decodeDocumentMatrixInPlace(decodedDocument);
            logger.debug('decodedDocumentMatrixInPlace');
            logger.debug(decodedDocumentMatrixInPlace);

            var documentMatrixDataBytes = Object.values(decodedDocumentMatrixInPlace);
            logger.debug('documentMatrixDataBytes');
            logger.debug(documentMatrixDataBytes);

            var travelRuleV3Template = this.decodeTravelRuleV3Template(documentMatrixDataBytes);
            logger.debug('travelRuleV3Template');
            logger.debug(travelRuleV3Template);

            var coinAddress = travelRuleV3Template.coinAddress;
            logger.debug('coinAddress');
            logger.debug(coinAddress);

            var coinType = travelRuleV3Template.coinType;
            logger.debug('coinType');
            logger.debug(coinType);
            var temp = coinType.split("_");
            var coinBlockchain = temp[0];
            logger.debug('coinBlockchain');
            logger.debug(coinBlockchain);
            var coinToken = temp[1];
            logger.debug('coinToken');
            logger.debug(coinToken);

            var dict = {};
            dict['type'] = 'WALLET';
            dict['version_code'] = versionCode;
            dict['coin_blockchain'] = coinBlockchain;
            dict['coin_token'] = coinToken;
            dict['coin_address'] = coinAddress;
            dict['trustAnchorAddress'] = result['trustAnchorAddress'];
            dict['attestation_hash'] = attestation_hash;

            dict['public_data'] = result['publicData'];
            dict['public_data_decoded'] = this.convertComponentsFromHex(result['publicData']);
            dict['coin_memo'] = this.convertComponentsFromHex(result['publicData']);

            dict['documents_matrix_encrypted'] = result['documentsMatrixEncrypted'];
            dict['documents_matrix_encrypted_decoded'] = this.convertComponentsFromHex(result['documentsMatrixEncrypted']);

            dict['availability_address_encrypted'] = result['availabilityAddressEncrypted'];
            dict['availability_address_encrypted_decoded'] = this.convertComponentsFromHex(result['availabilityAddressEncrypted']);

            logger.debug('taGetAttestationComponents');
            logger.debug(dict);

            var obj = {message: 'ta-get-attestation-components', data: dict};
            this.sendWebhookMessage(obj);

        } else if (versionCode == 2) {
            documentsMatrixEncrypted = this.unpackDocumentsMatrixEncrypted(documentsMatrixEncrypted);
            var dict = {};
            dict['type'] = 'WALLET';
            dict['document'] = documentsMatrixEncrypted;
            dict['memo'] = this.convertComponentsFromHex(result['availabilityAddressEncrypted']);


            dict['version_code'] = versionCode;
            dict['coin_blockchain'] = this.convertComponentsFromHex(result['availabilityAddressEncrypted']).trim();
            dict['coin_token'] = this.convertComponentsFromHex(result['availabilityAddressEncrypted']).trim();;
            dict['coin_address'] = documentsMatrixEncrypted;
            dict['coin_memo'] = this.convertComponentsFromHex(result['publicData']);

            dict['trustAnchorAddress'] = result['trustAnchorAddress'];
            dict['attestation_hash'] = attestation_hash;

            dict['public_data'] = result['publicData'];
            dict['public_data_decoded'] = this.convertComponentsFromHex(result['publicData']);

            dict['documents_matrix_encrypted'] = result['documentsMatrixEncrypted'];
            dict['documents_matrix_encrypted_decoded'] = this.convertComponentsFromHex(result['documentsMatrixEncrypted']);

            dict['availability_address_encrypted'] = result['availabilityAddressEncrypted'];
            dict['availability_address_encrypted_decoded'] = this.convertComponentsFromHex(result['availabilityAddressEncrypted']);

            logger.debug('taGetAttestationComponents');
            logger.debug(dict);

            var obj = {message: 'ta-get-attestation-components', data: dict};
            this.sendWebhookMessage(obj);
        }

    },
    trustAnchorGetAttestationArrayForUserAccount: async function(account){
       result = await TrustAnchorStorage.getAttestationKeccakArrayForIdentifiedAddress(account);
          logger.debug('getAttestationKeccakArrayForIdentifiedAddress result');
          logger.debug(result);

       var obj = {request: 'ta-get-attestation-array-for-user-account', result: result};
       this.sendWebhookMessage(obj);
    },
    taGetAttestationComponents: function (data,attestation_hash,trustAnchorAddress) {

      var obj;
      var documentsMatrixEncrypted = this.convertComponentsFromHex(data._documentsMatrixEncrypted);
      var decodedDocument = this.decodeDocument(documentsMatrixEncrypted);

      if (!decodedDocument) {
          logger.warn('Failed to decode document for attestation: ' + attestation_hash);
          return null;
      }

      var versionCode = decodedDocument.versionCode;

      if (versionCode == 3) {
          var encryptedData = decodedDocument.encryptedData;
          var decodedDocumentMatrixInPlace = this.decodeDocumentMatrixInPlace(decodedDocument);
          var documentMatrixDataBytes = Object.values(decodedDocumentMatrixInPlace);

          var travelRuleV3Template = this.decodeTravelRuleV3Template(documentMatrixDataBytes);
          var coinAddress = travelRuleV3Template.coinAddress;


          var coinType = travelRuleV3Template.coinType;
          var temp = coinType.split("_");
          var coinBlockchain = temp[0];
          var coinToken = temp[1];

          var dict = {};
          dict['type'] = 'WALLET';
          dict['version_code'] = versionCode;
          dict['coin_blockchain'] = coinBlockchain;
          dict['coin_token'] = coinToken;
          dict['coin_address'] = coinAddress;
          dict['trustAnchorAddress'] = trustAnchorAddress;
          dict['attestation_hash'] = attestation_hash;

          dict['public_data'] = data._publicData;
          dict['public_data_decoded'] = this.convertComponentsFromHex(data._documentsMatrixEncrypted);
          dict['coin_memo'] = this.convertComponentsFromHex(data._publicData);

          dict['documents_matrix_encrypted'] = data._documentsMatrixEncrypted;
          dict['documents_matrix_encrypted_decoded'] = this.convertComponentsFromHex(data._documentsMatrixEncrypted);

          dict['availability_address_encrypted'] = data._availabilityAddressEncrypted;
          dict['availability_address_encrypted_decoded'] = this.convertComponentsFromHex(data._availabilityAddressEncrypted).trim();

          console.log('taGetAttestationComponents');
          console.log(dict);

          obj = {message: 'ta-get-attestation-components', data: dict};

      } else if (versionCode == 2) {
          documentsMatrixEncrypted = this.unpackDocumentsMatrixEncrypted(documentsMatrixEncrypted);
          var dict = {};
          dict['type'] = 'WALLET';
          dict['document'] = documentsMatrixEncrypted;
          dict['memo'] = this.convertComponentsFromHex(data._availabilityAddressEncrypted).trim();


          dict['version_code'] = versionCode;
          dict['coin_blockchain'] = this.convertComponentsFromHex(data._availabilityAddressEncrypted).trim();
          dict['coin_token'] = this.convertComponentsFromHex(data._availabilityAddressEncrypted).trim();;
          dict['coin_address'] = documentsMatrixEncrypted;
          dict['coin_memo'] = this.convertComponentsFromHex(data._publicData);

          dict['trustAnchorAddress'] = trustAnchorAddress;
          dict['attestation_hash'] = attestation_hash;

          dict['public_data'] = data._publicData;
          dict['public_data_decoded'] = this.convertComponentsFromHex(data._publicData);

          dict['documents_matrix_encrypted'] = data._documentsMatrixEncrypted;
          dict['documents_matrix_encrypted_decoded'] = this.convertComponentsFromHex(data._documentsMatrixEncrypted);

          dict['availability_address_encrypted'] = data._availabilityAddressEncrypted;
          dict['availability_address_encrypted_decoded'] = this.convertComponentsFromHex(data._availabilityAddressEncrypted).trim();

          console.log('taGetAttestationComponents');
          console.log(dict);

          obj = {message: 'ta-get-attestation-components', data: dict};

      }

      return obj;

    },
    getIsTrustAnchorVerified: async function (user_id, account) {

        var obj = { user_id: user_id, message: "ta-is-verified", data: '', taAccount: account};

        if(account == 'noSelect'){

            obj.data = 'noSelect';

        }else{

            try {
                result = await TrustAnchorManager.isTrustAnchorVerified(account);
                logger.debug('isTrustAnchorVerified result');
                logger.debug(result);

                obj.data = result;
            } catch(e) {
                logger.error('isTrustAnchorVerified error , account : ' + account);
                obj.data = 'Failed';
            }

        }
        this.sendWebhookMessage(obj);
    },
    taGetBalance: async function (user_id, account) {

        var obj = { user_id: user_id, message: "ta-get-balance", data: '', taAccount: account};

        if(account == 'noSelect'){
            obj.data = 'noSelect';
        } else {
            try {
                result = await provider.getBalance(account);
                logger.debug('getBalance result');
                logger.debug(result);

                obj.data = result.toString();
            } catch(e) {
                logger.error('taGetBalance error , account : ' + account);
                obj.data = 'Failed';
            }
        }

        this.sendWebhookMessage(obj);
    },

    taGetTrustAnchorJurisdiction: async function(user_id, account_address) {
          result = await TrustAnchorManager.getTrustAnchorJurisdiction(account_address);
          logger.debug('getTrustAnchorJurisdiction result');
          logger.debug(result);

          var value = Number(result['value']);
          logger.debug(value);
          var obj = { user_id: user_id, message: "ta-get-jurisdiction", data: value };
          this.sendWebhookMessage(obj);

    },

    taSetKeyValuePair: async function(user_id, account, key_name, key_value) {

        let result = 'none';

        //get ta private key
        let taPk  = privateKeyForAddress(process.env.TRUST_ANCHOR_PK, account);
        //put your address private key
        let signer = new ethers.Wallet(normalizePrivateKey(taPk), provider);
        let addr   = await signer.getAddress();
        let nonceCount = await keyv.get(`nonceCount_${addr}`);
        //reconfig your contract connect with a new signer
        let TrustAnchorExtraData_UniqueWithAccount = TrustAnchorExtraData_Unique.connect(signer);
        try{
            result = await TrustAnchorExtraData_UniqueWithAccount.setTrustAnchorKeyValuePair(key_name, key_value, { nonce: nonceCount } );
        }catch(e){
            logger.error('setTrustAnchorKeyValuePair error , account : ' + taPk);
        }
        nonceCount++;
        //set nonceCount
        await keyv.set(`nonceCount_${addr}`, nonceCount);

        if (result == 'none') {
            var obj = { user_id: user_id, message: "ta-set-key-value-pair", data: 'fail' };
            this.sendWebhookMessage(obj);
            return;
        }

        logger.debug('setTrustAnchorKeyValuePair result');
        logger.debug(result);
        var value = Number(result['value']);
        logger.debug(value);
        var obj = { user_id: user_id, message: "ta-set-key-value-pair", data: value };
        this.sendWebhookMessage(obj);
    },

    trustAnchorGetNumberOfKeyValuePairs: async function (account) {
        result = await TrustAnchorExtraData_Unique.getTrustAnchorNumberOfKeyValuePairs(account);
        logger.debug('getTrustAnchorNumberOfKeyValuePairs result');
        logger.debug(result);

        var obj = {request: 'ta-get-number-of-key-value-pairs', result: result};
        this.sendWebhookMessage(obj);
    },
    trustAnchorGetKeyValuePairNameByIndex: async function(account, index) {

        result = await TrustAnchorExtraData_Unique.getTrustAnchorKeyValuePairNameByIndex(account, index);
        logger.debug('getTrustAnchorKeyValuePairNameByIndex result');
        logger.debug(result);

        var obj = {request: 'ta-get-key-value-pair-name-by-index', result: result};
        this.sendWebhookMessage(obj);
    },
    trustAnchorGetKeyPairValue: async function (account, key) {
        result = await TrustAnchorExtraData_Unique.getTrustAnchorKeyValuePairValue(account, key);
        logger.debug('getTrustAnchorKeyValuePairNameByIndex result');
        logger.debug(result);

        var obj = {request: 'ta-get-key-pair-value', result: result};
        this.sendWebhookMessage(obj);
    },
    taSetAttestation: async function (attestation_type, user_id, user_address, jurisdiction, effective_time, expiry_time, public_data, documents_matrix_encrypted, availability_address_encrypted, is_managed, ta_address) {
          //get ta private key
          let taPk  = privateKeyForAddress(process.env.TRUST_ANCHOR_PK, ta_address);
          //put your address private key
          let signer = new ethers.Wallet(normalizePrivateKey(taPk), provider);
          let addr   = await signer.getAddress();
          let nonceCount = await keyv.get(`nonceCount_${addr}`);
          //reconfig your contract connect with a new signer
          let TrustAnchorStorageWithAccount = TrustAnchorStorage.connect(signer);
          result = await TrustAnchorStorageWithAccount.setAttestation(
            user_address, jurisdiction, effective_time, expiry_time, public_data, documents_matrix_encrypted, availability_address_encrypted, is_managed,
            { nonce: nonceCount}
          );
          logger.debug('setAttestation result');
          logger.debug(result);

          // TransactionResponse carries bigints; flatten to JSON-safe data because this
          // object is stored as a Bull job result and posted to the webhook.
          result = toJsonSafe(result);

          result['documents_matrix_encrypted'] = this.convertFromByte32(documents_matrix_encrypted);
          result['public_data'] = this.convertFromByte32(public_data);
          result['availability_address_encrypted'] = this.convertFromByte32(availability_address_encrypted).trim();
          result['attestation_type'] = attestation_type;
          result['user_address'] = user_address;
          result['ta_address'] = ta_address;
          result['value'] = Number(result['value']);
          logger.debug(result);
          var obj = { user_id: user_id, message: "ta-set-attestation", data: result};
          nonceCount++;
          //set nonceCount
          await keyv.set(`nonceCount_${addr}`, nonceCount);

          return obj;
    },
    trustAnchorGetAttestationArrayForUserAccount: async function (account) {

        result = await TrustAnchorStorage.getAttestationKeccakArrayForIdentifiedAddress(account);
            logger.debug('getAttestationKeccakArrayForIdentifiedAddress result');
            logger.debug(result);

        var obj = {request: 'ta-get-attestation-array-for-user-account', result: result};
        this.sendWebhookMessage(obj);

    },
    createEmpyTransaction: async function (ta_address, nonce, chainId) {

      // Zero-value self transaction used to burn a stuck nonce
      let tx = {
        to: ta_address,
        value: 0n,
        nonce: nonce
      };
      if (chainId !== undefined && chainId !== null && chainId !== '') {
        tx.chainId = chainId;
      }

      //get ta private key
      let taPk  = privateKeyForAddress(process.env.TRUST_ANCHOR_PK, ta_address);
      if (!taPk) {
        throw new Error('No TRUST_ANCHOR_PK matches address ' + ta_address);
      }
      let signer = new ethers.Wallet(normalizePrivateKey(taPk), provider);
      // Sign and broadcast (ethers v5 code passed the unsigned tx to provider.sendTransaction, which could not work)
      let result = toJsonSafe(await signer.sendTransaction(tx));

      logger.debug('createEmpyTransaction result');
      logger.debug(result);

      var obj = {request: 'ta-create-empty-transaction', result: result};

      return obj;
    },
    waitForTransaction: async function(hash, confirmations = 2 ,timeout = 60000){
        return  provider.waitForTransaction(hash, confirmations, timeout);
    }
};
