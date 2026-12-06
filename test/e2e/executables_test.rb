# frozen_string_literal: true

require 'open3'
require 'fileutils'
require 'tmpdir'

# The same command-line cases against every executable: the CRuby launcher,
# the compact CRuby build (one file, snapshot embedded) and the mruby
# binary. Their behaviour must be identical.
ROOT = File.expand_path('../..', __dir__)
EXECUTABLES = {
  'CRuby bin/rhci' => [RbConfig.ruby, File.join(ROOT, 'bin', 'rhci')],
  'CRuby compact build/rhci.rb' => [RbConfig.ruby, File.join(ROOT, 'build', 'rhci.rb')],
  'mruby binary' => [File.join(ROOT, 'build', 'rhci', 'bin', 'rhci')]
}.freeze

def run_exe(cmd, args, stdin = '')
  out, err, status = Open3.capture3(*cmd, *args, stdin_data: stdin)
  [out, err, status.exitstatus]
end

EXECUTABLES.each do |label, cmd|
  RT.suite "e2e #{label}" do
    # stdout and stderr on one pipe: what was printed must come before the
    # exception (CRuby buffers stdout; a terminal shows both in order).
    RT.test 'output before an exception comes first, on one stream' do
      out, = Open3.capture2e(*cmd, '-c', '[1,2,undefined]')
      RT.eq "[1,2,*** Exception: Prelude.undefined\n", out
      out, = Open3.capture2e(*cmd, stdin_data: "[1,2,undefined]\n")
      RT.ok out.include?("[1,2,*** Exception: Prelude.undefined\n"), out.inspect
    end

    # Scripts: -r FILE ARG..., files loaded before -c/-x, a #! first line,
    # and a script run directly through its shebang (env -S).
    RT.test '-r runs a file\'s main like runghc; files before -c/-x are loaded' do
      Dir.mktmpdir('rhci-script') do |dir|
        script = File.join(dir, 'hello.hs')
        File.write(script, "#!/usr/bin/env -S #{cmd.join(' ')} -r\nimport System.Environment\n" \
                           "main :: IO ()\nmain = do { args <- getArgs; putStrLn (\"hello \" ++ unwords args); print (length args) }\n")
        RT.eq ["hello a b\n2\n", '', 0], run_exe(cmd, ['-r', script, 'a', 'b'])
        RT.eq ["hello x\n1\n", '', 0], run_exe(cmd, [script, '-x', 'main', 'x']), 'file then -x'
        File.chmod(0o755, script)
        RT.eq ["hello direct\n1\n", '', 0], run_exe([script], ['direct']), 'run through its #! line'
        lib = File.join(dir, 'Lib.hs')
        File.write(lib, "module Lib where\nsq :: Int -> Int\nsq x = x * x\n")
        RT.eq ["49\n", '', 0], run_exe(cmd, [lib, '-c', 'sq 7']), 'file then -c'
        File.write(script, "main :: IO ()\nmain = print (head ([] :: [Int]))\n")
        out, err, code = run_exe(cmd, ['-r', script])
        RT.eq ['', 1], [out, code], 'an exception exits 1'
        RT.ok err.include?('Prelude.head: empty list'), err
        File.write(script, "main :: IO ()\nmain = putStrLn (1 + True)\n")
        _, err, code = run_exe(cmd, ['-r', script])
        RT.eq 3, code, 'a type error exits 3'
        RT.ok !err.include?('Ok, '), 'no "Ok, loaded" line in one-shot mode'
        _, err, code = run_exe(cmd, ['-i', '-r', script])
        RT.eq 2, code, '-i needs -c or -x'
      end
    end

    # -p PROGRAM: -r with the program's text as an argument; main reads
    # stdin itself, and imports are found from the current directory.
    RT.test '-p runs a program given as its text' do
      upper = "import Data.Char\nmain :: IO ()\nmain = interact (map toUpper)\n"
      RT.eq ["ABC\nDEF\n", '', 0], run_exe(cmd, ['-p', upper], "abc\ndef\n")
      args = "import System.Environment\nmain = getArgs >>= print"
      RT.eq ["[\"a\",\"b c\",\"-x\"]\n", '', 0], run_exe(cmd, ['-p', args, 'a', 'b c', '-x'])
      out, err, code = run_exe(cmd, ['-p', "main :: IO ()\nmain = putStrLn (1 + True)\n"])
      RT.eq ['', 3], [out, code], 'a type error exits 3'
      RT.ok err.start_with?('<program>:2:'), err
      _, err, code = run_exe(cmd, ['-p', 'main = print (head ([] :: [Int]))'])
      RT.eq 1, code, 'an exception exits 1'
      RT.ok err.include?('Prelude.head: empty list'), err
      RT.eq 2, run_exe(cmd, ['-i', '-p', 'main = pure ()'])[2], '-i needs -c or -x'
      Dir.mktmpdir('rhci-program') do |dir|
        File.write(File.join(dir, 'Lib.hs'), "module Lib where\nsq :: Int -> Int\nsq x = x * x\n")
        out, err, status = Open3.capture3(*cmd, '-p', "import Lib\nmain = print (sq 7)", chdir: dir)
        RT.eq ["49\n", '', 0], [out, err, status.exitstatus], 'imports from the current directory'
      end
    end

    # The memory limit stops a program with a limit error (exit 1), and the
    # REPL goes on after it. The mruby binary counts its heap; CRuby checks
    # its resident size on Linux.
    RT.test '--max-memory stops a program at the limit' do
      big = 'let xs = [1..3000000::Int] in sum xs + length xs'
      out, err, code = run_exe(cmd, ['--max-memory', '150M', '-c', big])
      RT.eq ['', 1], [out, code]
      RT.ok err.include?('memory limit (150M) exceeded'), err
      out, = run_exe(cmd, ['--max-memory', '150M'], "#{big}\nsum [1..10::Int]\n")
      RT.ok out.include?('55'), "the REPL goes on after the limit: #{out.inspect}"
      RT.eq ["2\n", '', 0], run_exe(cmd, ['--max-memory', '150M', '-c', '1 + 1'])
      _, err, code = run_exe(cmd, ['--max-memory', 'lots', '-c', '1'])
      RT.eq 2, code
      RT.ok err.include?('not a size'), err
    end

    RT.test '--version' do
      RT.eq ["rhci #{Rhci::VERSION}\n", '', 0], run_exe(cmd, ['--version'])
    end

    RT.test 'usage error exits 2' do
      _, err, code = run_exe(cmd, ['-c'])
      RT.eq 2, code
      RT.ok err.start_with?('rhci: -c requires an expression'), err
    end

    RT.test '-c writes a String result raw; -x runs an IO action' do
      RT.eq ['Hello', '', 0], run_exe(cmd, ['-c', '"Hello"'])
      RT.eq ["hi λ\n", '', 0], run_exe(cmd, ['-x', 'putStrLn "hi \\955"'])
      _, err, code = run_exe(cmd, ['-c', 'putStrLn "x"'])
      RT.eq 3, code
      RT.ok err.include?('use rhci -x'), err
    end

    RT.test 'readFile, writeFile, appendFile: errors, locks, decoding (as GHCi)' do
      script = "writeFile \"a\" \"x\\n\"\nappendFile \"a\" \"y\"\nreadFile \"a\"\ns <- readFile \"a\"\n" \
               "writeFile \"a\" \"\"\nlength s\nwriteFile \"a\" \"z\"\nreadFile \"a\"\nreadFile \"bad.txt\"\n" \
               "readFile \"none\"\nreadFile \"dir\"\nwriteFile \"dir/../dir\" \"q\"\nlines <$> readFile \"text.txt\"\n"
      Dir.mktmpdir('rhci-e2e') do |dir|
        FileUtils.cp_r(File.join(ROOT, 'oracle', 'files_io', '.'), dir)
        out, err, status = Open3.capture3(*cmd, stdin_data: script, chdir: dir)
        RT.eq 0, status.exitstatus
        RT.eq "rhci> rhci> rhci> \"x\\ny\"\nrhci> rhci> rhci> 3\nrhci> rhci> \"z\"\nrhci> \"abrhci> rhci> rhci> rhci> " \
              "[\"line one\",\"\\955\\8594x\",\"last\"]\nrhci> \n", out
        RT.eq "*** Exception: a: withFile: resource busy (file is locked)\n" \
              "*** Exception: bad.txt: hGetContents: invalid argument (cannot decode byte sequence starting from 255)\n" \
              "*** Exception: none: openFile: does not exist (No such file or directory)\n" \
              "*** Exception: dir: openFile: inappropriate type (is a directory)\n" \
              "*** Exception: dir/../dir: withFile: inappropriate type (Is a directory)\n", err
      end
    end

    RT.test 'REPL quits on :q' do
      RT.eq [Rhci::CLI::PROMPT, '', 0], run_exe(cmd, [], ":q\n")
    end

    RT.test 'parse errors are reported with location and exit 3' do
      _, err, code = run_exe(cmd, ['-c', '1 +'])
      RT.eq 3, code
      RT.eq "<interactive>:1:4: parse error (possibly incorrect indentation or mismatched brackets)\n", err
      _, err, code = run_exe(cmd, ['-c', '(+)', '3 - -2'])
      RT.eq 3, code
      RT.ok err.include?('cannot mix'), err
    end

    RT.test ':{ :} groups lines with their layout; :qu abbreviates :quit' do
      out, err, code = run_exe(cmd, [], ":{\nlet a = \"x\"\n    b = a\n:}\nputStrLn b\n:qu\n")
      RT.eq 0, code
      RT.eq "rhci> rhci| rhci| rhci| rhci> x\nrhci> ", out
      RT.eq '', err
    end

    RT.test 'unknown commands; :t parses its argument' do
      out, err, = run_exe(cmd, [], ":foo\n:t 1 +\n:t 'x'\n")
      RT.eq "unknown command ':foo'\nuse :? for help.\n" \
            "<interactive>:1:4: parse error (possibly incorrect indentation or mismatched brackets)\n", err
      RT.ok out.include?("'x' :: Char\n"), out
    end

    RT.test 'stdin: -i, getArgs, getLine prompts, UTF-8 input, stderr' do
      RT.eq ["HÉ Λ\nX", '', 0], run_exe(cmd, ['-i', '-c', 'map toUpper'], "hé λ\nx")
      RT.eq ["Name: hi λ\n", '', 0],
            run_exe(cmd, ['-x', 'putStr "Name: " >> getLine >>= \\n -> putStrLn ("hi " ++ n)'], "λ\n")
      RT.eq ["one\ntwo three\n", '', 0], run_exe(cmd, ['-x', 'getArgs >>= mapM_ putStrLn', 'one', 'two three'])
      RT.eq ['', "e\n", 0], run_exe(cmd, ['-x', 'hPutStrLn stderr "e"'])
      _, err, code = run_exe(cmd, ['-x', 'getLine'])
      RT.eq 1, code
      RT.ok err.include?('<stdin>: hGetLine: end of file'), err
    end
  end
end
