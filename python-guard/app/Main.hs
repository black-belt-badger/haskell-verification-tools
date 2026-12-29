module Main (main) where

import Guard (run)
import System.Environment (getArgs)

main :: IO ()
main = getArgs >>= run
