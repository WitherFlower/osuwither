import std.string;
import std.typecons;

string _dedent(string arg) {
    assert(arg[0] == '\n');
    string result;
    int tabSize;
    foreach (i, line; arg[1..$].splitLines(Yes.keepTerminator)) {
        if (i == 0) {
            while (line[tabSize] == ' ') tabSize++;
        }
        result ~= line[tabSize..$];
    }
    return result;
}

enum dedent(string s) = _dedent(s);

int ilength(string s) => cast(int)s.length;
