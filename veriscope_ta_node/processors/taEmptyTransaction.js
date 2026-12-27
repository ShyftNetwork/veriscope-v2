const utility = require('../utility');

module.exports = function(job){

  return new Promise(async function(resolve, reject) {

    // This job is fed the failed status-check job's data, i.e. the ta-set-attestation
    // response { user_id, message, data: <tx> }. Fall back to the tx fields so the
    // stuck nonce is burned for the right account.
    const tx = (job.data && job.data.data) || {};
    try {
      if (tx.hash && !(await utility.isStuck(tx))) {
        return resolve({ skipped: 'the transaction is confirmed or still waiting' });
      }
    } catch (e) {
      return reject(e);
    }
    utility.createEmpyTransaction(
      job.data.ta_address || tx.from,
      job.data.nonce !== undefined ? job.data.nonce : tx.nonce,
      job.data.chainId !== undefined ? job.data.chainId : tx.chainId
    ).then(async function(response){
           resolve(response);
      }).catch(function(e){
           reject(new Error(e));
      });

  });

}
