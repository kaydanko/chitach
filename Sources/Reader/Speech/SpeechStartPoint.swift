import CoreGraphics
@preconcurrency import ReadiumShared

/// Місце, з якого починати читати: куди вказав курсор або де стоїть виділення.
///
/// Readium цього не дає. `PublicationSpeechSynthesizer.start(from:)` бере
/// `Locator`, а розбирає його `HTMLResourceContentIterator`: той шукає в
/// локаторі `cssSelector`, знаходить за ним елемент у розібраному файлі й від
/// нього веде відлік (`startIndex` у `flushText()`). Інших способів указати
/// місце немає: `progression` він дивиться лише тоді, коли селектора немає, і
/// рахує його як частку від кількості елементів, а не від тексту.
///
/// Локатор виділення, який дає сам Readium, селектора не має — лише прогрес
/// сторінки й сам текст. Читання з нього почалося б з початку сторінки, а не
/// з обраного місця. Тому селектор рахуємо самі, у тому ж вебвʼю.
///
/// Точність — абзац. Дрібніше Readium не вміє: початковим може стати лише
/// блоковий елемент (`breadcrumbs` складається саме з них), а на речення
/// синтезатор ріже вже після того, як почав з абзацу.
enum SpeechStartPoint {
    /// Звідки брати місце.
    enum Anchor {
        /// Точка в координатах вебвʼю — тобто `clientX`/`clientY` документа.
        case point(CGPoint)
        /// Початок поточного виділення.
        case selection
    }

    /// Локатор абзацу, у який вказали.
    ///
    /// `evaluate` виконує скрипт у видимому розвороті — передаємо саме
    /// замикання, а не навігатор, щоб ця логіка не залежала від Readium і
    /// перевірялася без нього.
    static func locator(
        at anchor: Anchor,
        publication: Publication,
        evaluate: (String) async -> Result<Any, Error>
    ) async -> Locator? {
        guard
            let value = try? await evaluate(script(for: anchor)).get(),
            let found = value as? [String: Any],
            let selector = found["selector"] as? String,
            let href = found["href"] as? String,
            let url = AnyURL(string: href)
        else {
            return nil
        }

        // Посилання з манифеста дає медіатип; без нього лишається звичайний
        // для EPUB xhtml.
        let link = publication.linkWithHREF(url)
        var locator = Locator(
            href: link?.url() ?? url,
            mediaType: link?.mediaType ?? .xhtml
        )
        locator.locations.cssSelector = selector
        return locator
    }

    /// Скрипт, що вертає `{ href, selector }` або `null`.
    ///
    /// Селектор складаємо тією ж мовою, якою його розуміє SwiftSoup на
    /// приймальному боці: `#id`, `tag` і `:nth-child(N)`, зчеплені `>`.
    /// Саме цей набір використовує сам Readium
    /// (`CSSSelectorGenerator` в `HTMLResourceContentIterator`), тож він
    /// перевірений обома сторонами.
    ///
    /// `:nth-child`, а не `:nth-of-type` — бо Readium домальовує в кінець
    /// `body` свій контейнер для підсвічування. Відлік від початку його не
    /// зачіпає, відлік з кінця зачіпав би.
    ///
    /// Блоковість перевіряємо за назвою теґу, а не за `display`: на
    /// приймальному боці її визначає таблиця теґів SwiftSoup, і computed
    /// style з нею розходиться (скажімо, `span` з `display: block`).
    private static func script(for anchor: Anchor) -> String {
        let node = switch anchor {
        case let .point(point): "nodeAt(\(point.x), \(point.y))"
        case .selection: "selectionNode()"
        }

        return """
        (function () {
          var BLOCK = {
            address: 1, article: 1, aside: 1, blockquote: 1, body: 1, caption: 1,
            center: 1, col: 1, colgroup: 1, dd: 1, details: 1, dir: 1, div: 1,
            dl: 1, dt: 1, fieldset: 1, figcaption: 1, figure: 1, footer: 1,
            form: 1, h1: 1, h2: 1, h3: 1, h4: 1, h5: 1, h6: 1, header: 1,
            hgroup: 1, hr: 1, li: 1, listing: 1, main: 1, math: 1, menu: 1,
            nav: 1, ol: 1, p: 1, plaintext: 1, pre: 1, section: 1, svg: 1,
            table: 1, tbody: 1, td: 1, tfoot: 1, th: 1, thead: 1, tr: 1, ul: 1
          };
          var SIMPLE_ID = new RegExp("^[A-Za-z][-A-Za-z0-9_]*$");

          function nodeAt(x, y) {
            if (document.caretPositionFromPoint) {
              var position = document.caretPositionFromPoint(x, y);
              if (position && position.offsetNode) { return position.offsetNode; }
            }
            if (document.caretRangeFromPoint) {
              var range = document.caretRangeFromPoint(x, y);
              if (range && range.startContainer) { return range.startContainer; }
            }
            return document.elementFromPoint(x, y);
          }

          function selectionNode() {
            var selection = window.getSelection();
            if (!selection || selection.rangeCount === 0) { return null; }
            return selection.getRangeAt(0).startContainer;
          }

          function blockAncestor(node) {
            if (!node) { return null; }
            var element = node.nodeType === 1 ? node : node.parentElement;
            while (element) {
              if (element === document.body) { return element; }
              if (BLOCK[element.tagName.toLowerCase()]) { return element; }
              element = element.parentElement;
            }
            return null;
          }

          function selectorFor(element) {
            var parts = [];
            while (element) {
              if (element === document.body) { parts.unshift("body"); break; }

              var id = element.getAttribute("id");
              if (id && SIMPLE_ID.test(id)) { parts.unshift("#" + id); break; }

              var index = 1;
              var sibling = element.previousElementSibling;
              while (sibling) { index += 1; sibling = sibling.previousElementSibling; }

              parts.unshift(element.tagName.toLowerCase() + ":nth-child(" + index + ")");
              element = element.parentElement;
            }
            return parts.length > 0 ? parts.join(" > ") : null;
          }

          var element = blockAncestor(\(node));
          if (!element) { return null; }

          var selector = selectorFor(element);
          var link = window.readium && window.readium.link;
          var href = link && link.href;
          if (!selector || !href) { return null; }

          return { href: href, selector: selector };
        })();
        """
    }
}
