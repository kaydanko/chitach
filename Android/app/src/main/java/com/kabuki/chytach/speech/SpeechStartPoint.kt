package com.kabuki.chytach.speech

import org.json.JSONObject
import org.readium.r2.shared.publication.Locator

/**
 * Місце, з якого починати читати: де стоїть виділення.
 *
 * Readium цього не дає. `TtsNavigatorFactory.createNavigator(initialLocator=)`
 * і `TtsNavigator.go(locator)` беруть `Locator`, а розбирає його
 * `HtmlResourceContentIterator`: той шукає в локаторі `cssSelector`, знаходить
 * за ним елемент у розібраному файлі й від нього веде відлік (`startIndex` у
 * `flushText()`). Інших способів указати місце немає: `progression` він
 * дивиться лише тоді, коли селектора немає.
 *
 * Локатор виділення, який дає сам Readium, селектора не має — `getCurrentSelection`
 * у його ж JS вертає тільки текст і прямокутник. Читання з такого локатора
 * починалося б з початку сторінки, а не з обраного місця. Тому селектор
 * рахуємо самі, у тому ж вебвʼю.
 *
 * Точність — абзац. Дрібніше Readium не вміє: початковим може стати лише
 * блоковий елемент (`breadcrumbs` складається саме з них), а на речення
 * синтезатор ріже вже після того, як почав з абзацу.
 *
 * Той самий підхід і той самий скрипт, що в `SpeechStartPoint.swift` у
 * Swift-версії: таблиця блокових теґів там відповідає SwiftSoup, тут — JSoup,
 * а це один і той самий перелік.
 */
object SpeechStartPoint {

    /**
     * Локатор абзацу, у якому стоїть виділення.
     *
     * @param base локатор поточної сторінки — з нього беремо адресу файла й
     *   медіатип, тобто рівно те, чого скрипт у документі не знає.
     * @param evaluate виконує скрипт у видимому вебвʼю й вертає результат так,
     *   як це робить `WebView.evaluateJavascript`: значення в JSON.
     *   Передаємо замикання, а не навігатор, щоб ця логіка не залежала від
     *   Readium і перевірялася без нього.
     */
    suspend fun locatorAtSelection(
        base: Locator,
        evaluate: suspend (String) -> String?,
    ): Locator? {
        val result = evaluate(SCRIPT)?.takeIf { it != "null" } ?: return null
        val selector = runCatching { JSONObject(result).optString("selector") }
            .getOrNull()
            ?.takeIf { it.isNotBlank() }
            ?: return null

        return base.copy(
            locations = Locator.Locations(
                otherLocations = mapOf("cssSelector" to selector)
            ),
            text = Locator.Text(),
        )
    }

    /**
     * Скрипт, що вертає `{ selector }` або `null`.
     *
     * Селектор складаємо тією ж мовою, якою його розуміє JSoup на
     * приймальному боці: `#id`, `tag` і `:nth-child(N)`, зчеплені `>`. Саме
     * цей набір використовує сам Readium (`css-selector-generator` у
     * `dom.js`), тож він перевірений обома сторонами.
     *
     * `:nth-child`, а не `:nth-of-type` — бо Readium домальовує свій
     * контейнер для підсвічування в кінець `body`. Відлік від початку його не
     * зачіпає, відлік з кінця зачіпав би.
     *
     * Блоковість перевіряємо за назвою теґу, а не за `display`: на
     * приймальному боці її визначає таблиця теґів JSoup (`Element.isBlock`), і
     * computed style з нею розходиться — скажімо, `span` із `display: block`.
     */
    private val SCRIPT = """
        (function () {
          var BLOCK = {
            address: 1, applet: 1, article: 1, aside: 1, blockquote: 1, body: 1,
            canvas: 1, caption: 1, center: 1, col: 1, colgroup: 1, dd: 1, del: 1,
            details: 1, dir: 1, div: 1, dl: 1, dt: 1, fieldset: 1, figcaption: 1,
            figure: 1, footer: 1, form: 1, frame: 1, frameset: 1, h1: 1, h2: 1,
            h3: 1, h4: 1, h5: 1, h6: 1, head: 1, header: 1, hgroup: 1, hr: 1,
            html: 1, ins: 1, li: 1, link: 1, listing: 1, main: 1, marquee: 1,
            math: 1, menu: 1, meta: 1, nav: 1, noframes: 1, noscript: 1, ol: 1,
            p: 1, plaintext: 1, pre: 1, script: 1, section: 1, style: 1, svg: 1,
            table: 1, tbody: 1, td: 1, template: 1, tfoot: 1, th: 1, thead: 1,
            title: 1, tr: 1, ul: 1, video: 1, audio: 1
          };
          var SIMPLE_ID = new RegExp("^[A-Za-z][-A-Za-z0-9_]*${'$'}");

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

          var element = blockAncestor(selectionNode());
          if (!element) { return null; }

          var selector = selectorFor(element);
          if (!selector) { return null; }

          return { selector: selector };
        })();
    """.trimIndent()
}
