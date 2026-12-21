## Shared imports/types for middleware modules

import ../types
import ../request
import ../response

export types
export request
export response

type
  ## ``Req`` type used by the middleware.
  Req* = types.Request
  ## ``Res`` type used by the middleware.
  Res* = types.Response
