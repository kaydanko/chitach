// Межа між Swift і тим єдиним шматком застосунку, який написаний не ним.
//
// Обгортка над ONNX Runtime мовою ObjC++ (`PiperSynthesizer`): C++ API рушія
// у Swift напряму не живе. Усе інше в застосунку — Swift.
#import "Reader/Speech/Piper/PiperSynthesizer.h"
