#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Один прогін моделі Piper: номери фонем на вході, звукові кадри на виході.
///
/// Обгортка над ONNX Runtime, і саме тому вона мовою ObjC++: C++ API рушія у
/// Swift напряму не живе, а C API в Swift виглядає як купа
/// `UnsafeMutablePointer` і ручного звільнення. Межа тут одна й вузька —
/// масив чисел туди, масив чисел назад, — тож і обгортці нема за чим
/// розростатися.
///
/// Потокобезпечна: `synthesize` можна кликати з будь-якого потоку, рушій це
/// дозволяє. Швидкість зміряна на M-процесорі: 2,33 с звуку за 0,08 с, тобто
/// 29× реального часу.
@interface PiperSynthesizer : NSObject

/// Частота звуку моделі. Для `uk_UA-ukrainian_tts-medium` це 22 050 Гц.
@property (nonatomic, readonly) double sampleRate;

/// Відкриває модель. Повертає `nil`, якщо файл не той: зіпсований, обрізаний
/// або взагалі не ONNX.
- (nullable instancetype)initWithModelPath:(NSString *)path
                                sampleRate:(double)sampleRate
                                     error:(NSError **)error NS_DESIGNATED_INITIALIZER;

- (instancetype)init NS_UNAVAILABLE;

/// Синтезує звук.
///
/// `tokens` — номери фонем від `PiperTokenizer`. `speaker` — номер голосу в
/// моделі (`lada` 0, `mykyta` 1, `tetiana` 2). `lengthScale` розтягує
/// тривалість: більше за одиницю — повільніше. Темп міняємо саме ним, а не
/// швидкістю відтворення: модель перелаштовує тривалість сама, без зсуву
/// висоти голосу.
///
/// Повертає кадри `float` від -1 до 1, по одному каналу.
- (nullable NSData *)synthesizeTokens:(const int64_t *)tokens
                                count:(NSUInteger)count
                              speaker:(int64_t)speaker
                          lengthScale:(float)lengthScale
                                error:(NSError **)error;

@end

NS_ASSUME_NONNULL_END
