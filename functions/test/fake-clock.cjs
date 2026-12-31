// Moves the clock for app code only. gRPC times its Firestore calls with
// Date.now(), so shifting it there too would expire every request at once.
const realNow = Date.now;

exports.setNow = now => {
  Date.now = () => {
    const caller = new Error().stack.split('\n')[2] || '';
    return /[\\/]@grpc[\\/]grpc-js[\\/]/.test(caller) ? realNow() : now();
  };
};
