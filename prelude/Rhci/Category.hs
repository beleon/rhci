-- Control.Category, ported from base-4.18 (GHC 9.6). Its own module
-- because its id and (.) clash with the Prelude's. Control.Category and
-- Control.Arrow (which re-exports (<<<) and (>>>)) are views of it
-- (LIBRARY_IMPLEMENTATIONS in lib/rhci/base_names.rb).
module Rhci.Category where

import Prelude hiding (id, (.))
import qualified Prelude

infixr 9 .
infixr 1 >>>, <<<

class Category cat where
  id :: cat a a
  (.) :: cat b c -> cat a b -> cat a c

instance Category (->) where
  id = Prelude.id
  (.) = (Prelude..)

(<<<) :: Category cat => cat b c -> cat a b -> cat a c
(<<<) = (.)

(>>>) :: Category cat => cat a b -> cat b c -> cat a c
f >>> g = g . f
