{-# LANGUAGE OverloadedStrings #-}

module LinkFixtures (linkFixtures) where

import Control.Exception (bracket_, finally)
import Control.Monad (forM_, unless)
import qualified Data.ByteString as BS
import qualified Data.Text as T
import qualified Data.Text.IO as Text
import System.Directory (createDirectoryIfMissing, removeFile)
import System.FilePath (takeDirectory, (</>))

-- The same shapes occur in either bundle. The callbacks exercise the real
-- transitive packer, archive round-trip and paired link checker.
linkFixtures :: String -> FilePath -> FilePath -> String
             -> IO FilePath -> (FilePath -> IO ()) -> (FilePath -> String -> IO ()) -> IO ()
linkFixtures package source fixture relative roundTrip validate refuse = do
  let origin = source </> relative
      absolute = "/package/" ++ package ++ "/docs/" ++ relative ++ "/detail.htm"
      write path text = do
        createDirectoryIfMissing True (takeDirectory path)
        Text.writeFile path text
      originFiles =
        [ ("supplement.htm", T.concat
            [ "<link href='supplement.css' rel='stylesheet'><h2 id='review-heading'>Heading</h2>"
            , "<a href='manual.md#review-title'>Manual</a><a name='old-name'></a>"
            , "<a href='", T.pack absolute, "#diagram'>Diagram</a>"
            , "<object data='drawing.svg'></object><svg><use xlink:href='inline.svg#mark'/>"
            , "<rect filter='url(inline-filter.svg#mark)' fill='url(#paint)'/><g id='paint'/></svg>"
            , "<a href='drawing.svg#svgView(viewBox(0,0,10,10))'>View</a>"
            , "<a href='drawing.svg#xywh=0,0,10,10&amp;t=1'>Region</a>"
            , "<a href='drawing.svg#paint&amp;t=1'>Time</a>"
            , "<picture><source srcset='source.svg 160w 80h, wide.svg 320w'>"
            , "<img srcset='data:image/svg+xml,%3Csvg%3E 1x, diagram,hi.svg 2x,"
            , " fallback.svg, invalid.svg invalid(foo, missing.svg), also-invalid.svg 0w,"
            , " non-html-space.svg 1x\160'></picture>"
            ])
        , ("supplement.css", "@import /* comment */ 'nested/theme.css' screen;")
        , ("nested/theme.css", T.concat
            [ "@import url('../supplement.css'); /* url(ignored.svg) */ "
            , "p {content:'url(ignored-string.svg)';background:url(../manual\\ badge.svg);"
            , "background-image:image-set(linear-gradient(red, blue) 3x,url('../lo.svg') 1x,"
            , "'../\\68 i.svg' type('image/svg+xml') 2x);"
            , "border-image-source:-webkit-image-set('../border.svg' 1x)}"
            ])
        , ("detail.htm", "<p id='diagram'>Detail</p>")
        , ("drawing.svg", T.concat
            [ "<?xml-stylesheet type='text/css' href='nested/figure&#45;review.css'?>"
            , "<svg xmlns='http://www.w3.org/2000/svg' xmlns:link='http://www.w3.org/1999/xlink' xmlns:other='urn:fixture'>"
            , "<image href='nested/inner.svg'/><image link:href='legacy.svg'/>"
            , "<use href='symbols.svg#mark'/>"
            , "<style><![CDATA[.sample { filter: url(effects.svg#blend) }]]></style>"
            , "<other:style>.sample { filter: url(foreign-style.svg) }</other:style>"
            , "<defs><linearGradient id='paint'/></defs></svg>"
            ])
        , ("nested/figure-review.css", ".sample { opacity: 0.8 }")
        , ("effects.svg", "<svg xmlns='http://www.w3.org/2000/svg'><filter id='blend'/></svg>")
        ] ++ [(name, symbol) | name <- ["symbols.svg","inline.svg","inline-filter.svg"]]
          ++ [(name, badge) | name <- ["source.svg","wide.svg","diagram,hi.svg","fallback.svg",
                 "lo.svg","hi.svg","border.svg","manual badge.svg","nested/inner.svg","legacy.svg"]]
      symbol = "<svg xmlns='http://www.w3.org/2000/svg'><symbol id='mark'/></svg>"
      badge = "<svg xmlns='http://www.w3.org/2000/svg'/>"
  write (fixture </> "index.html")
    "<a href='łódź.html'>Literal</a><a href='%C5%82%C3%B3d%C5%BA.html'>Escaped</a><a href='supplement.htm'>Supplement</a>"
  write (fixture </> "łódź.html") "<p>Linked page</p>"
  write (fixture </> "manual.md") "# Review Title\n\n[Heading](supplement.htm#review-heading)\n\n[Named](supplement.htm#old-name)\n"
  forM_ originFiles (\(file, text) -> write (origin </> file) text)
  extracted <- roundTrip
  validate extracted
  let packaged = extracted </> relative
      broken page url = page ++ ": broken required link " ++ url
      missing page url = page ++ ": missing anchor " ++ url
      removeTarget file diagnostic = do
        let path = packaged </> file
        bytes <- BS.readFile path
        bracket_ (removeFile path) (BS.writeFile path bytes) (refuse extracted diagnostic)
      changeTarget file value diagnostic = do
        let path = packaged </> file
        bytes <- BS.readFile path
        Text.writeFile path value
        refuse extracted diagnostic `finally` BS.writeFile path bytes
  forM_ originFiles $ \(file, _) -> do
    original <- BS.readFile (origin </> file)
    copied <- BS.readFile (packaged </> file)
    unless (original == copied) (fail ("Transitive link copied different bytes: " ++ file))
  forM_ ["source.svg","wide.svg","diagram,hi.svg","fallback.svg"] $ \file ->
    removeTarget file (broken "supplement.htm" file)
  forM_ ["lo.svg","hi.svg","border.svg","manual badge.svg"] $ \file ->
    removeTarget file (broken "nested/theme.css" ("../" ++ file))
  removeTarget "detail.htm" (broken "supplement.htm" (absolute ++ "#diagram"))
  changeTarget "detail.htm" "<p>Detail</p>" (missing "supplement.htm" (absolute ++ "#diagram"))
  removeTarget "drawing.svg" (broken "supplement.htm" "drawing.svg")
  forM_ [("nested/inner.svg","nested/inner.svg"),("legacy.svg","legacy.svg"),
         ("nested/figure-review.css","nested/figure-review.css"),("effects.svg","effects.svg#blend"),
         ("symbols.svg","symbols.svg#mark")] $ \(file,url) -> removeTarget file (broken "drawing.svg" url)
  forM_ [("drawing.svg","symbols.svg"),("supplement.htm","inline.svg"),
         ("supplement.htm","inline-filter.svg")] $ \(page,file) -> do
    removeTarget file (broken page (file ++ "#mark"))
    changeTarget file (T.replace "id='mark'" "id='other'" symbol) (missing page (file ++ "#mark"))
  removeTarget "łódź.html" (broken "index.html" "%C5%82%C3%B3d%C5%BA.html")
  supplement <- Text.readFile (packaged </> "supplement.htm")
  let malformedRoute = "/package/" ++ package ++ "/unexpected"
  changeTarget "supplement.htm" (supplement <> "<a href='" <> T.pack malformedRoute <> "'>Malformed package route</a>")
    ("unknown package in " ++ malformedRoute)
  changeTarget "supplement.htm" (T.replace " id='review-heading'" "" supplement)
    (missing "manual.md" "supplement.htm#review-heading")
  putStrLn (package ++ ": transitive HTML, Markdown, CSS, SVG and UTF-8 link regressions passed")
