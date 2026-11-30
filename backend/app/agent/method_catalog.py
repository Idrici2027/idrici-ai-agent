"""كتالوج مرجعي لأسماء الأساليب الشائعة (S01) — **بيانات فقط**.

وظيفته الوحيدة: مساعدة محرك التعرف في ``method_library.py`` على توليد صيغ
البحث (الاسم العلمي، الاختصارات، المرادفات، الاسم العربي/الإنجليزي، أسماء
المؤلفين المعروفين) وعلى كشف الأسماء الملتبسة.

قواعد صارمة لاستخدامه (تُفحص في الاختبارات):

* **ليس مصدراً ولا دليلاً.** لا يُحتسب أي إدخال هنا ضمن «المصادر الموثوقة»
  ولا يرفع درجة التحقق؛ كل ما فيه فرضيات بحث تُثبَت أو تُنفى بمصادر مجلوبة
  فعلاً من الشبكة.
* أسماء المؤلفين هنا لا تُحفظ كمؤلفين «مؤكدين» إلا إذا ظهر اسم عائلة
  أحدهم في نص مصدر مجلوب وموثَّق (انظر ``confirm_authors``).
* غياب أسلوب عن الكتالوج لا يعني فشل التعرف: محرك البحث يعمل بدونه.
* إضافة أسلوب جديد هنا لا تتطلب أي تعديل في المحرك.

الحقول:
  id         معرّف ثابت (يُستخدم في طلب التوضيح)
  canonical  الاسم الإنجليزي المعتمد للبحث
  academic   الاسم الأكاديمي الكامل
  abbr       اختصارات وصيغ مختصرة
  synonyms   مرادفات وأسماء بديلة بالإنجليزية
  ar         أسماء عربية شائعة
  authors    أشهر من ارتبطوا بالأسلوب (فرضية بحث)
  domain     وصف المجال
  domain_key ml | stats | signal | numerical | optimization | social | engineering
  related    مصطلحات مرتبطة تُستخدم عند ضعف النتائج
  group      معرّف مجموعة الأسماء المتشابهة (اختصار واحد لمعانٍ مختلفة)
  prior      ترجيح المعنى داخل المجموعة (للمجموعات فقط)
  blurb_ar   وصف عربي قصير يظهر للمستخدم عند طلب التوضيح (للمجموعات فقط)
"""

from __future__ import annotations

import json
from pathlib import Path
from typing import Any

CATALOG: list[dict[str, Any]] = [
    # ------------------------------------------------------------ تعلم آلة
    {"id": "kmeans", "canonical": "k-means clustering",
     "academic": "k-means clustering algorithm",
     "abbr": ["k-means", "kmeans"],
     "synonyms": ["Lloyd's algorithm", "Lloyd-Forgy algorithm", "Voronoi iteration"],
     "ar": ["كي مينز", "خوارزمية كي مينز", "التجميع بالمتوسطات", "ك-متوسطات"],
     "authors": ["Stuart Lloyd", "James MacQueen", "Edward Forgy", "Hugo Steinhaus"],
     "domain": "machine learning / clustering", "domain_key": "ml",
     "related": ["centroid", "Voronoi diagram", "vector quantization"]},
    {"id": "pca", "canonical": "principal component analysis",
     "academic": "principal component analysis",
     "abbr": ["PCA"], "synonyms": ["Karhunen-Loeve transform", "Hotelling transform"],
     "ar": ["تحليل المكونات الرئيسية", "تحليل المركبات الأساسية", "تحليل المكونات الأساسية"],
     "authors": ["Karl Pearson", "Harold Hotelling"],
     "domain": "statistics / dimensionality reduction", "domain_key": "stats",
     "related": ["singular value decomposition", "eigendecomposition", "covariance matrix"]},
    {"id": "svm", "canonical": "support vector machine",
     "academic": "support vector machine",
     "abbr": ["SVM"], "synonyms": ["support-vector network", "support vector classifier"],
     "ar": ["آلة المتجهات الداعمة", "آلات المتجهات الداعمة", "آلة متجه الدعم"],
     "authors": ["Vladimir Vapnik", "Corinna Cortes", "Bernhard Boser", "Isabelle Guyon"],
     "domain": "machine learning / classification", "domain_key": "ml",
     "related": ["kernel trick", "maximum margin classifier", "hinge loss"]},
    {"id": "random_forest", "canonical": "random forest",
     "academic": "random forest",
     "abbr": ["RF"], "synonyms": ["random decision forests"],
     "ar": ["الغابات العشوائية", "الغابة العشوائية", "غابة القرار العشوائية"],
     "authors": ["Leo Breiman", "Tin Kam Ho"],
     "domain": "machine learning / ensemble methods", "domain_key": "ml",
     "related": ["bagging", "decision tree", "ensemble learning"]},
    {"id": "lstm", "canonical": "long short-term memory",
     "academic": "long short-term memory",
     "abbr": ["LSTM"], "synonyms": ["LSTM network"],
     "ar": ["الذاكرة طويلة وقصيرة المدى", "الذاكرة الطويلة قصيرة المدى"],
     "authors": ["Sepp Hochreiter", "Jurgen Schmidhuber"],
     "domain": "deep learning / recurrent networks", "domain_key": "ml",
     "related": ["recurrent neural network", "vanishing gradient", "gated recurrent unit"]},
    {"id": "gradient_descent", "canonical": "gradient descent",
     "academic": "gradient descent",
     "abbr": [], "synonyms": ["steepest descent"],
     "ar": ["الانحدار التدريجي", "النزول التدريجي", "هبوط التدرج"],
     "authors": ["Augustin-Louis Cauchy"],
     "domain": "optimization", "domain_key": "optimization",
     "related": ["stochastic gradient descent", "learning rate", "convex optimization"]},
    {"id": "linear_regression", "canonical": "linear regression",
     "academic": "ordinary least squares linear regression",
     "abbr": ["OLS"], "synonyms": ["ordinary least squares", "least squares regression"],
     "ar": ["الانحدار الخطي", "الانحدار الخطي البسيط"],
     "authors": ["Adrien-Marie Legendre", "Carl Friedrich Gauss"],
     "domain": "statistics / regression", "domain_key": "stats",
     "related": ["least squares", "coefficient of determination", "residuals"]},
    {"id": "logistic_regression", "canonical": "logistic regression",
     "academic": "logistic regression",
     "abbr": [], "synonyms": ["logit model", "logistic model"],
     "ar": ["الانحدار اللوجستي", "الانحدار اللوجيستي"],
     "authors": ["David Cox"],
     "domain": "statistics / classification", "domain_key": "stats",
     "related": ["sigmoid function", "log-odds", "maximum likelihood"]},
    {"id": "naive_bayes", "canonical": "naive Bayes classifier",
     "academic": "naive Bayes classifier",
     "abbr": ["NB"], "synonyms": ["naive Bayes", "idiot Bayes"],
     "ar": ["مصنف بايز الساذج", "بايز الساذج", "مصنف بايز البسيط"],
     "authors": [],
     "domain": "machine learning / probabilistic classification", "domain_key": "ml",
     "related": ["Bayes' theorem", "conditional independence"]},
    {"id": "knn", "canonical": "k-nearest neighbors algorithm",
     "academic": "k-nearest neighbors algorithm",
     "abbr": ["kNN", "k-NN"], "synonyms": ["nearest neighbor classification"],
     "ar": ["أقرب الجيران", "خوارزمية أقرب الجيران", "أقرب k جار"],
     "authors": ["Evelyn Fix", "Joseph Hodges", "Thomas Cover", "Peter Hart"],
     "domain": "machine learning / instance-based learning", "domain_key": "ml",
     "related": ["distance metric", "lazy learning"]},
    {"id": "decision_tree", "canonical": "decision tree learning",
     "academic": "decision tree learning",
     "abbr": ["CART", "ID3"], "synonyms": ["classification and regression tree"],
     "ar": ["شجرة القرار", "أشجار القرار"],
     "authors": ["Leo Breiman", "Ross Quinlan"],
     "domain": "machine learning / supervised learning", "domain_key": "ml",
     "related": ["information gain", "Gini impurity", "pruning"]},
    {"id": "backprop", "canonical": "backpropagation",
     "academic": "backpropagation of errors",
     "abbr": ["backprop"], "synonyms": ["backward propagation of errors"],
     "ar": ["الانتشار العكسي", "الانتشار الخلفي", "الانتشار العكسي للخطأ"],
     "authors": ["David Rumelhart", "Geoffrey Hinton", "Ronald Williams"],
     "domain": "deep learning / training", "domain_key": "ml",
     "related": ["chain rule", "gradient descent", "neural network"]},
    {"id": "gan", "canonical": "generative adversarial network",
     "academic": "generative adversarial network",
     "abbr": ["GAN"], "synonyms": ["GANs"],
     "ar": ["الشبكات التوليدية التنافسية", "الشبكة التوليدية التنافسية"],
     "authors": ["Ian Goodfellow"],
     "domain": "deep learning / generative models", "domain_key": "ml",
     "related": ["generator", "discriminator", "minimax game"]},
    {"id": "dbscan", "canonical": "DBSCAN",
     "academic": "density-based spatial clustering of applications with noise",
     "abbr": ["DBSCAN"], "synonyms": [],
     "ar": ["دي بي سكان", "التجميع القائم على الكثافة"],
     "authors": ["Martin Ester", "Hans-Peter Kriegel", "Jorg Sander", "Xiaowei Xu"],
     "domain": "machine learning / clustering", "domain_key": "ml",
     "related": ["density-based clustering", "OPTICS"]},
    {"id": "hierarchical_clustering", "canonical": "hierarchical clustering",
     "academic": "hierarchical cluster analysis",
     "abbr": [], "synonyms": ["agglomerative clustering", "HCA"],
     "ar": ["التجميع الهرمي", "العنقدة الهرمية"],
     "authors": [],
     "domain": "machine learning / clustering", "domain_key": "ml",
     "related": ["dendrogram", "linkage criterion"]},
    {"id": "adaboost", "canonical": "AdaBoost",
     "academic": "adaptive boosting",
     "abbr": ["AdaBoost"], "synonyms": ["adaptive boosting"],
     "ar": ["أدابوست", "التعزيز التكيفي"],
     "authors": ["Yoav Freund", "Robert Schapire"],
     "domain": "machine learning / ensemble methods", "domain_key": "ml",
     "related": ["boosting", "weak learner"]},
    {"id": "gradient_boosting", "canonical": "gradient boosting",
     "academic": "gradient boosting",
     "abbr": ["GBM"], "synonyms": ["gradient boosted trees", "gradient boosting machine"],
     "ar": ["التعزيز التدريجي", "تعزيز التدرج"],
     "authors": ["Jerome Friedman"],
     "domain": "machine learning / ensemble methods", "domain_key": "ml",
     "related": ["boosting", "XGBoost", "decision tree"]},
    {"id": "tsne", "canonical": "t-distributed stochastic neighbor embedding",
     "academic": "t-distributed stochastic neighbor embedding",
     "abbr": ["t-SNE", "tSNE"], "synonyms": [],
     "ar": ["تضمين الجيران العشوائي الموزع"],
     "authors": ["Laurens van der Maaten", "Geoffrey Hinton"],
     "domain": "machine learning / visualization", "domain_key": "ml",
     "related": ["dimensionality reduction", "manifold learning"]},
    {"id": "som", "canonical": "self-organizing map",
     "academic": "self-organizing map",
     "abbr": ["SOM"], "synonyms": ["Kohonen map"],
     "ar": ["الخريطة ذاتية التنظيم", "خريطة كوهونن"],
     "authors": ["Teuvo Kohonen"],
     "domain": "machine learning / unsupervised learning", "domain_key": "ml",
     "related": ["competitive learning", "vector quantization"]},
    {"id": "em", "canonical": "expectation-maximization algorithm",
     "academic": "expectation-maximization algorithm",
     "abbr": ["EM algorithm"], "synonyms": ["EM"],
     "ar": ["خوارزمية التوقع والتعظيم", "خوارزمية التوقع-التعظيم"],
     "authors": ["Arthur Dempster", "Nan Laird", "Donald Rubin"],
     "domain": "statistics / latent variable models", "domain_key": "stats",
     "related": ["maximum likelihood", "Gaussian mixture model"]},
    {"id": "hmm", "canonical": "hidden Markov model",
     "academic": "hidden Markov model",
     "abbr": ["HMM"], "synonyms": [],
     "ar": ["نموذج ماركوف المخفي", "نموذج ماركوف الخفي"],
     "authors": ["Leonard Baum", "Lloyd Welch"],
     "domain": "statistics / sequence models", "domain_key": "stats",
     "related": ["Viterbi algorithm", "Baum-Welch algorithm", "Markov chain"]},
    {"id": "mcmc", "canonical": "Markov chain Monte Carlo",
     "academic": "Markov chain Monte Carlo",
     "abbr": ["MCMC"], "synonyms": ["Metropolis-Hastings algorithm"],
     "ar": ["مونت كارلو سلسلة ماركوف", "سلسلة ماركوف مونت كارلو"],
     "authors": ["Nicholas Metropolis", "W. K. Hastings"],
     "domain": "statistics / Bayesian computation", "domain_key": "stats",
     "related": ["Gibbs sampling", "Monte Carlo method"]},
    # ------------------------------------------------------------ إحصاء/عددي
    {"id": "lasso", "canonical": "lasso (statistics)",
     "academic": "least absolute shrinkage and selection operator",
     "abbr": ["LASSO", "lasso"], "synonyms": ["L1 regularization"],
     "ar": ["لاسو", "انحدار لاسو"],
     "authors": ["Robert Tibshirani"],
     "domain": "statistics / regularized regression", "domain_key": "stats",
     "related": ["regularization", "variable selection", "ridge regression"]},
    {"id": "ridge", "canonical": "ridge regression",
     "academic": "Tikhonov regularization",
     "abbr": [], "synonyms": ["Tikhonov regularization", "L2 regularization"],
     "ar": ["انحدار ريدج", "انحدار الحرف"],
     "authors": ["Arthur Hoerl", "Robert Kennard", "Andrey Tikhonov"],
     "domain": "statistics / regularized regression", "domain_key": "stats",
     "related": ["multicollinearity", "shrinkage"]},
    {"id": "monte_carlo", "canonical": "Monte Carlo method",
     "academic": "Monte Carlo method",
     "abbr": [], "synonyms": ["Monte Carlo simulation", "Monte Carlo experiment"],
     "ar": ["طريقة مونت كارلو", "محاكاة مونت كارلو"],
     "authors": ["Stanislaw Ulam", "John von Neumann", "Nicholas Metropolis"],
     "domain": "numerical methods / simulation", "domain_key": "numerical",
     "related": ["random sampling", "variance reduction"]},
    {"id": "newton", "canonical": "Newton's method",
     "academic": "Newton-Raphson method",
     "abbr": [], "synonyms": ["Newton-Raphson method", "Newton-Raphson"],
     "ar": ["طريقة نيوتن", "طريقة نيوتن-رافسون"],
     "authors": ["Isaac Newton", "Joseph Raphson"],
     "domain": "numerical analysis / root finding", "domain_key": "numerical",
     "related": ["root-finding algorithm", "quadratic convergence"]},
    {"id": "fem", "canonical": "finite element method",
     "academic": "finite element method",
     "abbr": ["FEM", "FEA"], "synonyms": ["finite element analysis"],
     "ar": ["طريقة العناصر المحدودة", "العناصر المنتهية"],
     "authors": ["Richard Courant", "Ray Clough"],
     "domain": "numerical analysis / engineering simulation", "domain_key": "numerical",
     "related": ["mesh", "partial differential equation", "Galerkin method"]},
    {"id": "fft", "canonical": "fast Fourier transform",
     "academic": "fast Fourier transform",
     "abbr": ["FFT"], "synonyms": ["Cooley-Tukey algorithm"],
     "ar": ["تحويل فورييه السريع", "تحويل فوريير السريع"],
     "authors": ["James Cooley", "John Tukey"],
     "domain": "signal processing", "domain_key": "signal",
     "related": ["discrete Fourier transform", "frequency domain"]},
    {"id": "kalman", "canonical": "Kalman filter",
     "academic": "Kalman filter",
     "abbr": [], "synonyms": ["linear quadratic estimation"],
     "ar": ["مرشح كالمان", "مرشّح كالمان", "فلتر كالمان"],
     "authors": ["Rudolf Kalman"],
     "domain": "signal processing / state estimation", "domain_key": "signal",
     "related": ["state estimation", "extended Kalman filter", "recursive estimation"]},
    {"id": "simulated_annealing", "canonical": "simulated annealing",
     "academic": "simulated annealing",
     "abbr": ["SA"], "synonyms": [],
     "ar": ["التلدين المحاكى", "التلدين المحاكي", "المحاكاة التلدينية"],
     "authors": ["Scott Kirkpatrick", "Daniel Gelatt", "Mario Vecchi"],
     "domain": "optimization / metaheuristics", "domain_key": "optimization",
     "related": ["metaheuristic", "Metropolis algorithm"]},
    {"id": "genetic_algorithm", "canonical": "genetic algorithm",
     "academic": "genetic algorithm",
     "abbr": ["GA"], "synonyms": ["evolutionary algorithm"],
     "ar": ["الخوارزمية الجينية", "الخوارزميات الجينية"],
     "authors": ["John Holland"],
     "domain": "optimization / evolutionary computation", "domain_key": "optimization",
     "related": ["crossover", "mutation", "fitness function"]},
    # ------------------------------------------------------------ مناهج بحث/إدارة
    {"id": "delphi", "canonical": "Delphi method",
     "academic": "Delphi method",
     "abbr": [], "synonyms": ["Delphi technique"],
     "ar": ["طريقة دلفي", "أسلوب دلفي", "تقنية دلفي"],
     "authors": ["Norman Dalkey", "Olaf Helmer"],
     "domain": "forecasting / expert consensus", "domain_key": "social",
     "related": ["expert panel", "consensus forecasting"]},
    {"id": "ahp", "canonical": "analytic hierarchy process",
     "academic": "analytic hierarchy process",
     "abbr": ["AHP"], "synonyms": [],
     "ar": ["عملية التحليل الهرمي", "التحليل الهرمي"],
     "authors": ["Thomas Saaty"],
     "domain": "decision analysis / multi-criteria", "domain_key": "social",
     "related": ["pairwise comparison", "multi-criteria decision analysis"]},

    # ------------------------------------------------------------ أسماء متشابهة
    # CNN: المعنى الأول طاغٍ بوضوح (يُعتمد مع تسجيل البدائل)، الباقي نادر.
    {"id": "cnn_convolutional", "group": "cnn", "prior": 0.90,
     "canonical": "convolutional neural network",
     "academic": "convolutional neural network",
     "abbr": ["CNN", "ConvNet"], "synonyms": ["ConvNet", "shift invariant neural network"],
     "ar": ["الشبكة العصبية الالتفافية", "الشبكات العصبية الالتفافية", "الشبكة العصبونية التلافيفية"],
     "authors": ["Yann LeCun", "Kunihiko Fukushima"],
     "domain": "deep learning / computer vision", "domain_key": "ml",
     "related": ["convolution", "pooling", "feature map"],
     "blurb_ar": "شبكة عصبية عميقة تُستخدم غالباً في الصور"},
    {"id": "cnn_condensed", "group": "cnn", "prior": 0.05,
     "canonical": "condensed nearest neighbor rule",
     "academic": "condensed nearest neighbor",
     "abbr": ["CNN"], "synonyms": ["Hart's condensed nearest neighbour"],
     "ar": ["قاعدة أقرب جار المكثفة"],
     "authors": ["Peter Hart"],
     "domain": "machine learning / instance selection", "domain_key": "ml",
     "related": ["instance selection", "nearest neighbor search"],
     "blurb_ar": "قاعدة لاختيار عينات التدريب المهمة في أقرب الجيران"},
    {"id": "cnn_cellular", "group": "cnn", "prior": 0.05,
     "canonical": "cellular neural network",
     "academic": "cellular neural network",
     "abbr": ["CNN"], "synonyms": ["cellular nonlinear network"],
     "ar": ["الشبكة العصبية الخلوية"],
     "authors": ["Leon Chua", "Lin Yang"],
     "domain": "nonlinear circuits / image processing", "domain_key": "signal",
     "related": ["cellular automaton", "nonlinear circuit"],
     "blurb_ar": "شبكة دوائر خلوية متفاعلة محلياً"},
    # LDA: معنيان متكافئان تقريباً ⇒ يُطلب توضيح.
    {"id": "lda_linear", "group": "lda", "prior": 0.5,
     "canonical": "linear discriminant analysis",
     "academic": "linear discriminant analysis",
     "abbr": ["LDA"], "synonyms": ["Fisher's linear discriminant", "discriminant function analysis"],
     "ar": ["التحليل التمييزي الخطي", "تحليل التمايز الخطي"],
     "authors": ["Ronald Fisher"],
     "domain": "statistics / supervised classification", "domain_key": "stats",
     "related": ["Fisher discriminant", "dimensionality reduction", "within-class scatter"],
     "blurb_ar": "أسلوب إحصائي للتصنيف وتقليص الأبعاد بفصل الفئات"},
    {"id": "lda_latent", "group": "lda", "prior": 0.5,
     "canonical": "latent Dirichlet allocation",
     "academic": "latent Dirichlet allocation",
     "abbr": ["LDA"], "synonyms": ["LDA topic model"],
     "ar": ["تخصيص ديريشليه الكامن", "تخصيص ديريكليه الكامن"],
     "authors": ["David Blei", "Andrew Ng", "Michael Jordan"],
     "domain": "machine learning / topic modeling", "domain_key": "ml",
     "related": ["topic model", "Dirichlet distribution", "bag of words"],
     "blurb_ar": "نموذج احتمالي لاستخراج المواضيع من النصوص"},
    # ICA
    {"id": "ica_independent", "group": "ica", "prior": 0.6,
     "canonical": "independent component analysis",
     "academic": "independent component analysis",
     "abbr": ["ICA"], "synonyms": ["blind source separation"],
     "ar": ["تحليل المكونات المستقلة"],
     "authors": ["Pierre Comon", "Aapo Hyvarinen"],
     "domain": "signal processing / statistics", "domain_key": "signal",
     "related": ["blind source separation", "FastICA", "non-Gaussianity"],
     "blurb_ar": "فصل إشارات مستقلة مختلطة (مثل فصل الأصوات)"},
    {"id": "ica_imperialist", "group": "ica", "prior": 0.4,
     "canonical": "imperialist competitive algorithm",
     "academic": "imperialist competitive algorithm",
     "abbr": ["ICA"], "synonyms": [],
     "ar": ["خوارزمية المنافسة الإمبريالية"],
     "authors": ["Esmaeil Atashpaz-Gargari", "Caro Lucas"],
     "domain": "optimization / evolutionary computation", "domain_key": "optimization",
     "related": ["metaheuristic", "evolutionary computation"],
     "blurb_ar": "خوارزمية تحسين مستوحاة من التنافس بين الإمبراطوريات"},
]


# ---------------------------------------------------------------- امتدادات معتمدة
#
# أسماء وصيغ بديلة وأساليب جديدة **بعد موافقة المستخدم فقط**: ملف
# ``catalog_extensions.json`` يُنشأ بالأمر ``source_discovery approve-*`` أو يدوياً،
# ولا يكتب فيه الاكتشاف الآلي أبداً (لتفادي الضجيج وانتحال الأسماء). مدخل بلا
# ``"approved": true`` يُتجاهل. يُدمج في ``CATALOG`` عند الاستيراد؛ وأي عيب في الملف
# لا يُسقط الاستيراد بل يُسجَّل في ``EXTENSION_PROBLEMS``.

EXTENSIONS_PATH = Path(__file__).with_name("catalog_extensions.json")
_LIST_FIELDS = ("abbr", "synonyms", "ar", "authors", "related")
_DOMAIN_KEYS = ("ml", "stats", "signal", "numerical", "optimization", "social", "engineering")


def _merge_list(dst: list[str], extra: Any) -> None:
    seen = {x.lower() for x in dst}
    for x in extra if isinstance(extra, list) else []:
        x = " ".join(str(x).split())
        if x and len(x) <= 120 and x.lower() not in seen:
            dst.append(x)
            seen.add(x.lower())


def apply_extensions(path: Path | str | None = None) -> list[str]:
    """يدمج الامتدادات المعتمدة في CATALOG؛ يعيد قائمة العيوب (لا يرمي أبداً)."""
    problems: list[str] = []
    p = Path(path or EXTENSIONS_PATH)
    if not p.is_file():
        return problems
    try:
        data = json.loads(p.read_text(encoding="utf-8"))
    except (OSError, ValueError) as exc:
        return [f"تعذّر قراءة الامتدادات: {type(exc).__name__}"]
    by_id = entries_by_id()
    for item in (data.get("aliases", []) if isinstance(data, dict) else []):
        if not (isinstance(item, dict) and item.get("approved") is True):
            continue
        entry = by_id.get(str(item.get("id")))
        if entry is None:
            problems.append(f"صيغ بديلة لمعرّف غير موجود: {item.get('id')}")
            continue
        for f in _LIST_FIELDS:
            _merge_list(entry.setdefault(f, []), item.get(f))
    for item in (data.get("methods", []) if isinstance(data, dict) else []):
        if not (isinstance(item, dict) and item.get("approved") is True):
            continue
        ident, canon = str(item.get("id") or ""), " ".join(str(item.get("canonical") or "").split())
        if not ident or not canon or ident in by_id or item.get("domain_key") not in _DOMAIN_KEYS:
            problems.append(f"أسلوب جديد مرفوض (معرّف/اسم/مجال غير صالح أو مكرر): {ident}")
            continue
        entry = {"id": ident, "canonical": canon, "academic": str(item.get("academic") or canon),
                 "domain": str(item.get("domain") or item["domain_key"]),
                 "domain_key": item["domain_key"]}
        for f in _LIST_FIELDS:
            entry[f] = []
            _merge_list(entry[f], item.get(f))
        CATALOG.append(entry)
        by_id[ident] = entry
    return problems


def entries_by_id() -> dict[str, dict[str, Any]]:
    return {e["id"]: e for e in CATALOG}


EXTENSION_PROBLEMS = apply_extensions()


def group_members(group: str) -> list[dict[str, Any]]:
    return [e for e in CATALOG if e.get("group") == group]


def entry_forms(entry: dict[str, Any]) -> list[tuple[str, str, str]]:
    """كل صيغ الإدخال كثلاثيات (النص، النوع، اللغة)."""
    out: list[tuple[str, str, str]] = []
    out.append((entry["canonical"], "alias", "en"))
    if entry.get("academic"):
        out.append((entry["academic"], "academic", "en"))
    out += [(a, "abbreviation", "en") for a in entry.get("abbr", [])]
    out += [(s, "synonym", "en") for s in entry.get("synonyms", [])]
    out += [(a, "translation_ar", "ar") for a in entry.get("ar", [])]
    return out
