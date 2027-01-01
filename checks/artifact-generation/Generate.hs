import Control.Monad (unless, when)
import System.Environment (getArgs)
import System.Exit (exitFailure)
import System.FilePath ((</>))

main :: IO ()
main = do
  arguments <- getArgs
  case arguments of
    [stem, mode, "argument with spaces", output] -> do
      title <- readFile "fixture title.txt"
      writeFile (output </> stem ++ ".tui.yaml") ("title: " ++ title)
      writeFile (output </> stem ++ ".scxml") ("<scxml name=\"" ++ stem ++ "\"/>\n")
      writeFile (output </> "guide.md") ("# " ++ title)
      when (mode == "fail") exitFailure
      unless (mode == "missing") (writeFile (output </> "bindings.json") "{\"bindings\":[]}\n")
      when (mode == "extra") (writeFile (output </> "unexpected.txt") "fifth output\n")
    _ -> fail "Expected the fixture arguments and output directory"
