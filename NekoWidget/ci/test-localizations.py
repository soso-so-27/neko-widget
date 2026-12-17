import json
import unittest

from check_localizations import missing, unique, validate


def item(japanese, english):
    return {"localizations": {lang: {"stringUnit": {"state": "translated", "value": value}}
                              for lang, value in (("ja", japanese), ("en", english))}}


class LocalizationGuard(unittest.TestCase):
    def test_missing_blank_copied_and_unreviewed(self):
        translation = item("写真", "Photo")
        validate("写真", translation)
        translation["localizations"]["en"]["stringUnit"]["state"] = "needs_review"
        with self.assertRaises(ValueError):
            validate("写真", translation)
        del translation["localizations"]["en"]
        with self.assertRaises(KeyError):
            validate("写真", translation)
        for text in ("", " ", "写真"):
            with self.assertRaises(ValueError):
                validate("写真", item("写真", text))
        with self.assertRaises(ValueError):
            validate("写真", item("画像", "Photo"))
        with self.assertRaises(ValueError):
            json.loads('{"写真":1,"写真":2}', object_pairs_hook=unique)

    def test_arguments_preserve_type_index_and_count(self):
        key = "%@の%d枚"
        validate(key, item(key, "%2$d photos of %1$@"))
        validate("70%です", item("70%です", "70% confidence"))
        for text in ("Photos", "%d photos of %@", "%1$d photos of %2$@", "%3$d photos of %1$@",
                     "%2$d photos of %@", "%2$d photos of %1$@ %1$@"):
            with self.assertRaises(ValueError):
                validate(key, item(key, text))
        with self.assertRaises(ValueError):
            validate("${applicationName}で見る", item("${applicationName}で見る", "Show"))

    def test_unregistered_swift_literal_and_verbatim(self):
        source = '''#if DEBUG
Text("内部用")
#else
Text("新規")
#endif
Label(
  "写真", systemImage: "photo")
Text(verbatim: "写真")
Text(verbatim: "日本語")
String(localized: "見出し")
.accessibilityLabel("開く")
'''
        self.assertEqual([line for line, _, _ in missing(source, {"写真"})], [4, 8, 10, 11])


if __name__ == "__main__":
    unittest.main()
