// Restricted DB transport contract. The executor must run parameterized SQL
// under sct_push_worker_simulated, never a client JWT or service_role.
// No connection, credential or scheduler is provisioned by this module.
export function createRestrictedWorkerRepository(execute) {
  if (typeof execute !== 'function') throw new Error('WORKER_TRANSPORT_REQUIRED');
  const uuid = value => {
    if (typeof value !== 'string' || !/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/.test(value)) throw new Error('INVALID_WORKER_HANDLE');
    return value;
  };
  const invoke = (name, placeholders, params) => execute('SELECT coalesce(to_jsonb(sct_push_private.'+name+'('+placeholders+')),\'null\'::jsonb)', params);
  return Object.freeze({
    acquire: () => invoke('worker_acquire','',[]),
    maintain: r => invoke('worker_maintain','$1::uuid',[uuid(r)]),
    claim: r => invoke('worker_claim','$1::uuid',[uuid(r)]),
    begin: (r,j) => invoke('worker_begin','$1::uuid,$2::uuid,$3::uuid',[uuid(r),uuid(j.id),uuid(j.lease)]),
    finish: (r,j,o) => {
      if (!['accepted','transient','configuration','unregistered','invalid_argument','ambiguous'].includes(o.kind) || (o.kind==='transient' ? !Number.isInteger(o.delay)||o.delay<60||o.delay>900 : o.delay!==null)) throw new Error('INVALID_SIMULATED_CLASSIFICATION');
      return invoke('worker_finish','$1::uuid,$2::uuid,$3::uuid,$4::text,$5::integer',[uuid(r),uuid(j.id),uuid(j.lease),o.kind,o.delay]);
    },
    release: r => invoke('worker_release','$1::uuid',[uuid(r)]),
    metrics: () => invoke('worker_metrics','',[]),
  });
}
